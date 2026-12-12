// Saves shared between the Mac and the player's Apple TV
// (GTAIV_SAVE_SYNC, the launcher's "Saves synced" option, on): before the
// game starts (the launcher) and after it quits (main.cpp), the Mac finds
// its paired devices with this port's app (a bundle id with
// "libertypromax") through Xcode's devicectl, by cable or network, and per
// save file (savegames/user_*/SGTA4nn and ControlMap.dat) the newer copy
// wins: copied to the side that has an older one or none. A copy about to
// be replaced (either side's) is kept first in <data>/save-backups/<time>/<device>/. Files are
// never deleted (devicectl cannot). Without Xcode, or with no device in
// reach, nothing happens.

#import <Foundation/Foundation.h>

#include <cstdio>
#include <cstdlib>

#include "save_paths.h"

namespace {

NSString* const kSavesRel = @(save_paths::kSavesRel);

void Say(NSString* s) { std::fprintf(stderr, "save sync: %s\n", s.UTF8String); }

// The port's data folder (the runtime's DataDir on macOS).
NSString* DataDir() {
  if (const char* x = std::getenv("XDG_DATA_HOME"); x && *x) return [@(x) stringByAppendingPathComponent:@"gtaiv"];
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/gtaiv"];
}

// xcrun devicectl ARGS --json-output FILE: its "result", or nil (with the
// command's stderr in *err when asked: a listing that fails because the
// device is unreachable must not read as "the device has no saves").
NSDictionary* DevicectlRun(NSArray<NSString*>* args, NSString** err) {
  NSString* json = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSString* errPath = [json stringByAppendingString:@".err"];
  NSTask* t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
  NSMutableArray* a = [NSMutableArray arrayWithObject:@"devicectl"];
  [a addObjectsFromArray:args];
  [a addObjectsFromArray:@[ @"--timeout", @"20", @"--quiet", @"--json-output", json ]];
  t.arguments = a;
  t.standardOutput = NSFileHandle.fileHandleWithNullDevice;
  [NSFileManager.defaultManager createFileAtPath:errPath contents:nil attributes:nil];
  t.standardError = [NSFileHandle fileHandleForWritingAtPath:errPath];
  if (![t launchAndReturnError:nil]) {
    if (err) *err = @"";
    [NSFileManager.defaultManager removeItemAtPath:json error:nil];
    [NSFileManager.defaultManager removeItemAtPath:errPath error:nil];
    return nil;
  }
  [t waitUntilExit];
  NSData* d = [NSData dataWithContentsOfFile:json];
  if (err) *err = [NSString stringWithContentsOfFile:errPath encoding:NSUTF8StringEncoding error:nil] ?: @"";
  [NSFileManager.defaultManager removeItemAtPath:json error:nil];
  [NSFileManager.defaultManager removeItemAtPath:errPath error:nil];
  if (t.terminationStatus != 0 || !d) return nil;
  NSDictionary* j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
  return [j isKindOfClass:NSDictionary.class] ? j[@"result"] : nil;
}

// The devicectl runner, replaceable in tests (tests/save_sync_mac_test.mm).
NSDictionary* (*DevicectlFn)(NSArray<NSString*>*, NSString**) = &DevicectlRun;

bool DevicectlCopy(NSArray<NSString*>* args) {
  return DevicectlFn(args, nullptr) != nil;
}

// `path`, or path with " 2", " 3", ... until it does not exist.
NSString* FirstFreePath(NSString* path) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* freePath = path;
  for (uint32_t n = 2; [fm fileExistsAtPath:freePath]; n++)
    freePath = [path stringByAppendingFormat:@" %u", n];
  return freePath;
}

// Keeps the loser of a replacement under `backups` (one folder per device
// per run; a second replacement of the same save gets a numbered name):
// nothing is removed without a copy kept first.
bool KeepCopy(NSString* from, NSString* backups, NSString* rel) {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* dest = FirstFreePath([backups stringByAppendingPathComponent:rel]);
  [fm createDirectoryAtPath:dest.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                 attributes:nil error:nil];
  return [fm copyItemAtPath:from toPath:dest error:nil];
}

bool IsSave(NSString* rel) {
  NSString* name = rel.lastPathComponent;
  return rel.pathComponents.count == 2 && save_paths::IsProfileFolder(rel.pathComponents[0].UTF8String) &&
         save_paths::IsSyncedName(name.UTF8String);
}

// The saves on the Mac: relative path -> modification time.
NSDictionary<NSString*, NSDate*>* LocalSaves(NSString* root) {
  NSMutableDictionary* out = [NSMutableDictionary dictionary];
  NSDirectoryEnumerator* e = [NSFileManager.defaultManager enumeratorAtPath:root];
  for (NSString* rel in e) {
    if (!IsSave(rel)) continue;
    NSDictionary* attrs = [NSFileManager.defaultManager attributesOfItemAtPath:[root stringByAppendingPathComponent:rel]
                                                                         error:nil];
    if ([attrs.fileType isEqualToString:NSFileTypeRegular] && attrs.fileSize > 0)
      out[rel] = attrs.fileModificationDate;
  }
  return out;
}

void SyncDevice(NSString* device, NSString* name, NSString* app, NSString* deviceRoot, NSString* localRoot,
                NSString* backups) {
  NSString* listingErr = nil;
  NSDictionary* listing = DevicectlFn(@[ @"device", @"info", @"files", @"--device", device, @"--domain-type",
                                         @"appDataContainer", @"--domain-identifier", app, @"--subdirectory",
                                         deviceRoot ],
                                      &listingErr);
  if (!listing) {
    // A failed listing that says the folder is not there is a device with
    // no saves yet; any other failure (unreachable, timed out) must not
    // read as "no saves" and push every Mac save over the device's. The
    // phrases are devicectl's own for a missing path; anything else (in
    // particular "device not found") fails closed.
    NSString* low = listingErr.lowercaseString ?: @"";
    if ([low containsString:@"does not exist"] || [low containsString:@"no such file"]) {
      listing = @{@"files" : @[]};
    } else {
      Say([NSString stringWithFormat:@"%@: could not list its saves (%@), not syncing", name, listingErr]);
      return;
    }
  }
  NSMutableDictionary<NSString*, NSDate*>* remote = [NSMutableDictionary dictionary];
  NSISO8601DateFormatter* iso = [NSISO8601DateFormatter new];
  iso.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
  if (![listing[@"files"] isKindOfClass:NSArray.class]) {
    Say([NSString stringWithFormat:@"%@: unusable saves listing, not syncing", name]);
    return;
  }
  for (NSDictionary* f in listing[@"files"]) {
    if (![f isKindOfClass:NSDictionary.class]) continue;
    NSString* rel = f[@"relativePath"];
    if (![f[@"resources"][@"isDirectory"] boolValue] && IsSave(rel)) {
      NSString* when = f[@"metadata"][@"lastModDate"];
      NSDate* d = [iso dateFromString:when];
      if (!d) d = [[NSISO8601DateFormatter new] dateFromString:when];  // without fractions
      if (!d) {  // a save we cannot date must not read as absent
        Say([NSString stringWithFormat:@"%@: save %@ has no readable date, not syncing", name, rel]);
        return;
      }
      remote[rel] = d;
    }
  }
  NSDictionary<NSString*, NSDate*>* local = LocalSaves(localRoot);
  NSString* keepRoot = [backups stringByAppendingPathComponent:device];  // by id, not the (unsafe) name
  NSMutableSet* all = [NSMutableSet setWithArray:local.allKeys];
  [all addObjectsFromArray:remote.allKeys];
  NSFileManager* fm = NSFileManager.defaultManager;
  for (NSString* rel in all) {
    NSDate* l = local[rel];
    NSDate* r = remote[rel];
    NSString* path = [localRoot stringByAppendingPathComponent:rel];
    // Seconds only: devicectl lists whole seconds.
    const double lt = l ? floor(l.timeIntervalSince1970) : 0, rt = r ? floor(r.timeIntervalSince1970) : 0;
    if (rt > lt + 1) {  // the device's is newer: to the Mac
      if (l && !KeepCopy(path, keepRoot, rel)) {
        Say([NSString stringWithFormat:@"%@ from %@: could not back up the Mac copy, not replaced", rel, name]);
        continue;
      }
      NSString* tmp = [path stringByAppendingString:@".sync"];
      [fm removeItemAtPath:tmp error:nil];  // a stale temp must not pass the size check below
      [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES
                     attributes:nil error:nil];
      // The listing carries no size: an empty file that landed is no save.
      NSDictionary* tmpAttrs = nil;
      if (DevicectlCopy(@[ @"device", @"copy", @"from", @"--device", device, @"--domain-type",
                           @"appDataContainer", @"--domain-identifier", app, @"--source",
                           [deviceRoot stringByAppendingPathComponent:rel], @"--destination", tmp ]) &&
          (tmpAttrs = [fm attributesOfItemAtPath:tmp error:nil]) &&
          [tmpAttrs.fileType isEqualToString:NSFileTypeRegular] && tmpAttrs.fileSize > 0) {
        // Atomic where the live file exists; the backup above is the
        // fallback if even this fails.
        const bool placed = [fm fileExistsAtPath:path]
            ? [fm replaceItemAtURL:[NSURL fileURLWithPath:path] withItemAtURL:[NSURL fileURLWithPath:tmp]
                    backupItemName:nil options:0 resultingItemURL:nil error:nil]
            : [fm moveItemAtPath:tmp toPath:path error:nil];
        if (!placed) {
          Say([NSString stringWithFormat:@"%@ from %@: could not install the copy (kept at %@)", rel, name, tmp]);
          continue;
        }
        [fm setAttributes:@{NSFileModificationDate : r} ofItemAtPath:path error:nil];
        Say([NSString stringWithFormat:@"%@ from %@", rel, name]);
      } else {
        [fm removeItemAtPath:tmp error:nil];
        Say([NSString stringWithFormat:@"%@ from %@: copy failed", rel, name]);
      }
    } else if (lt > rt + 1) {  // the Mac's is newer: to the device
      if (r) {  // the device's copy is about to be replaced: keep it first
        NSString* dest = [[keepRoot stringByAppendingPathComponent:rel] stringByDeletingLastPathComponent];
        [fm createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];
        NSString* keep = FirstFreePath([dest stringByAppendingPathComponent:rel.lastPathComponent]);
        NSDictionary* keepAttrs = nil;
        if (!DevicectlCopy(@[ @"device", @"copy", @"from", @"--device", device, @"--domain-type",
                              @"appDataContainer", @"--domain-identifier", app, @"--source",
                              [deviceRoot stringByAppendingPathComponent:rel], @"--destination", keep ]) ||
            !(keepAttrs = [fm attributesOfItemAtPath:keep error:nil]) ||
            ![keepAttrs.fileType isEqualToString:NSFileTypeRegular] || keepAttrs.fileSize == 0) {
          [fm removeItemAtPath:keep error:nil];  // an empty backup backs nothing up
          Say([NSString stringWithFormat:@"%@ to %@: could not back up the device copy, not replaced", rel, name]);
          continue;
        }
      }
      if (DevicectlCopy(@[ @"device", @"copy", @"to", @"--device", device, @"--domain-type",
                           @"appDataContainer", @"--domain-identifier", app, @"--source", path,
                           @"--destination", [deviceRoot stringByAppendingPathComponent:rel] ]))
        Say([NSString stringWithFormat:@"%@ to %@", rel, name]);
      else
        Say([NSString stringWithFormat:@"%@ to %@: copy failed", rel, name]);
    }
  }
}

}  // namespace

// Blocking; `when` is for the log ("before the game", "after the game").
extern "C" void GtaivSyncSaves(const char* when) {
  const char* on = std::getenv("GTAIV_SAVE_SYNC");
  if (on && *on == '0') return;
  @autoreleasepool {
    if (![NSFileManager.defaultManager isExecutableFileAtPath:@"/usr/bin/xcrun"]) return;
    NSDictionary* list = DevicectlFn(@[ @"list", @"devices" ], nullptr);
    if (!list) return;  // no Xcode
    NSString* localRoot = [DataDir() stringByAppendingPathComponent:kSavesRel];
    NSDateFormatter* stamp = [NSDateFormatter new];
    stamp.dateFormat = @"yyyy-MM-dd_HH-mm-ss";
    NSString* backups = [[DataDir() stringByAppendingPathComponent:@"save-backups"]
        stringByAppendingPathComponent:[stamp stringFromDate:NSDate.date]];
    Say([NSString stringWithFormat:@"%s", when]);
    for (NSDictionary* dev in list[@"devices"]) {
      NSString* platform = dev[@"hardwareProperties"][@"platform"];
      if (![dev[@"hardwareProperties"][@"reality"] isEqual:@"physical"] ||
          ![platform isEqual:@"tvOS"] ||  // (the iPad: through iCloud, save_cloud.mm)
          [dev[@"connectionProperties"][@"tunnelState"] isEqual:@"unavailable"])
        continue;
      NSString* device = dev[@"identifier"];
      NSString* name = dev[@"deviceProperties"][@"name"] ?: device;
      NSDictionary* apps = DevicectlFn(@[ @"device", @"info", @"apps", @"--device", device ], nullptr);
      for (NSDictionary* a in apps[@"apps"]) {
        NSString* bundle = a[@"bundleIdentifier"];
        if ([bundle rangeOfString:@"libertypromax"].location == NSNotFound) continue;
        // Its data: Documents/gtaiv on the iPad, Library/Caches/gtaiv on Apple TV.
        NSString* data = [platform isEqual:@"tvOS"] ? @"Library/Caches/gtaiv" : @"Documents/gtaiv";
        SyncDevice(device, name, bundle, [data stringByAppendingPathComponent:kSavesRel], localRoot, backups);
      }
    }
  }
}
