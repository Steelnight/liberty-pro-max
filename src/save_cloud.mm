// Saves through iCloud Drive (GTAIV_SAVE_SYNC, on): the iPad app's
// iCloud container (shown in iCloud Drive as "Liberty Pro Max") holds a
// copy of every save, and each device, Mac and iPad, keeps its own saves
// and that copy in step:
//   - at start, before the game reads its saves: newer copies come down;
//   - while it runs, every 20 s, and when it quits: newer saves go up.
// Per file (savegames/user_*/SGTA4nn and ControlMap.dat) the newer one wins
// by the time it was written on the device that wrote it, kept in a sidecar
// (<file>.json: time, SHA-256, device) because iCloud does not carry file
// times; a copy whose content does not match its sidecar yet (still on its
// way) is left for the next round. The loser of every replacement, on
// either side, goes to Backups/<time> <device>/ in the container first, so
// no save is lost to a clash. Nothing is ever deleted.
//
// The container: the iPad app's own (its entitlement); on the Mac, the
// folder iCloud Drive keeps for it under ~/Library/Mobile Documents
// (GTAIV_ICLOUD_CONTAINER: its name, e.g. iCloud~io~github~you~libertypromax;
// default: the one there with "libertypromax" in its name).

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#include <TargetConditionals.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <mutex>
#include <string>
#include <thread>

#include "save_paths.h"

namespace {

NSString* const kSavesRel = @(save_paths::kSavesRel);

void Say(NSString* s) { std::fprintf(stderr, "save cloud: %s\n", s.UTF8String); }

bool On() {
  const char* e = std::getenv("GTAIV_SAVE_SYNC");
  return !(e && *e == '0');
}

// The port's data folder: XDG_DATA_HOME/gtaiv (set on iOS by main.cpp), or
// the Mac's Application Support/gtaiv.
NSString* DataDir() {
  if (const char* x = std::getenv("XDG_DATA_HOME"); x && *x) return [@(x) stringByAppendingPathComponent:@"gtaiv"];
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/gtaiv"];
}

NSString* DeviceName() {
#if TARGET_OS_OSX
  return NSHost.currentHost.localizedName ?: @"Mac";
#else
  return NSProcessInfo.processInfo.hostName ?: @"iPad";
#endif
}

// The container's Documents folder, or nil (no iCloud, or not signed in).
// A nil found early (iCloud not ready yet) is retried, throttled to one
// lookup a few seconds: the first lookup can be slow, and callers are
// sync threads, not the main thread.
NSString* CloudDir() {
  static std::mutex mu;
  static NSString* dir = nil;
  static std::chrono::steady_clock::time_point last{};
  std::lock_guard<std::mutex> lock(mu);
  if (const char* t = std::getenv("GTAIV_ICLOUD_DIR"); t && *t) return @(t);  // tests: authoritative
  if (dir) return dir;
  const auto now = std::chrono::steady_clock::now();
  if (last != std::chrono::steady_clock::time_point{} && now - last < std::chrono::seconds(5)) return nil;
  last = now;
  NSFileManager* fm = NSFileManager.defaultManager;
  if (const char* t = std::getenv("GTAIV_ICLOUD_DIR"); t && *t) return dir = @(t);  // tests: any folder
#if TARGET_OS_OSX
  NSString* mobile = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Mobile Documents"];
  NSString* name = nil;
  if (const char* e = std::getenv("GTAIV_ICLOUD_CONTAINER"); e && *e) name = @(e);
  if (!name)
    for (NSString* n in [fm contentsOfDirectoryAtPath:mobile error:nil])
      if ([n rangeOfString:@"libertypromax"].location != NSNotFound) name = n;
  if (!name) return nil;
  return dir = [[mobile stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Documents"];
#else
  NSURL* u = [fm URLForUbiquityContainerIdentifier:nil];  // slow the first time: not on the main thread
  return dir = u ? [u.path stringByAppendingPathComponent:@"Documents"] : nil;
#endif
}

NSString* Sha256(NSString* path) {
  NSData* d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
  if (!d) return nil;
  unsigned char h[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(d.bytes, CC_LONG(d.length), h);
  NSMutableString* s = [NSMutableString string];
  for (unsigned char c : h) [s appendFormat:@"%02x", c];
  return s;
}

bool IsSave(NSString* rel) {
  NSString* name = rel.lastPathComponent;
  return rel.pathComponents.count == 2 && save_paths::IsProfileFolder(rel.pathComponents[0].UTF8String) &&
         save_paths::IsSyncedName(name.UTF8String);
}

// A regular file with something in it (an empty copy is no save).
bool NonEmptyFile(NSString* path) {
  NSDictionary* attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  return [attrs.fileType isEqualToString:NSFileTypeRegular] && attrs.fileSize > 0;
}

NSDate* MTime(NSString* path) {
  return [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
}

// A cloud copy's sidecar: its write time and hash, or nil when the copy
// and its sidecar do not match (yet).
NSDictionary* CloudMeta(NSString* file) {
  NSData* d = [NSData dataWithContentsOfFile:[file stringByAppendingString:@".json"]];
  NSDictionary* m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  if (![m isKindOfClass:NSDictionary.class] || !m[@"time"] || !m[@"sha256"]) return nil;
  if (![Sha256(file) isEqualToString:m[@"sha256"]]) return nil;
  return m;
}

// The time a cloud copy's sidecar gives, whether or not the copy matches it
// yet (0: none).
double SidecarTime(NSString* file) {
  NSData* d = [NSData dataWithContentsOfFile:[file stringByAppendingString:@".json"]];
  NSDictionary* m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
  id t = [m isKindOfClass:NSDictionary.class] ? m[@"time"] : nil;
  return [t isKindOfClass:NSNumber.class] ? [t doubleValue] : 0;
}

// A save the game is writing right now (CreateFile truncates it in place,
// then fills it): true once its time has not moved for 2 s (or 0.3 s when
// the time is in the future, a clock-ahead writer's save, whose age can
// never reach 2 s); waits at most ~2 s.
bool Settled(NSString* path) {
  NSDate* last = nil;
  NSDate* since = NSDate.date;
  for (int i = 0;; ++i) {
    NSDate* t = MTime(path);
    if (!t) return false;  // gone (or unreadable) mid-wait: not settled
    if (![t isEqualToDate:last]) {
      last = t;
      since = t.timeIntervalSinceNow > 0 ? NSDate.date : t;  // an old file's age counts from the first look
    }
    const double need = t.timeIntervalSinceNow > 0 ? 0.3 : 2.0;
    if ([NSDate.date timeIntervalSinceDate:since] >= need) return true;
    if (i == 20) return false;
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
  }
}

// Not yet on this device: iCloud keeps a placeholder; ask for the file.
void Fetch(NSString* file) {
#if !TARGET_OS_OSX
  NSFileManager* fm = NSFileManager.defaultManager;
  NSURL* u = [NSURL fileURLWithPath:file];
  [fm startDownloadingUbiquitousItemAtURL:u error:nil];
  [fm startDownloadingUbiquitousItemAtURL:[NSURL fileURLWithPath:[file stringByAppendingString:@".json"]] error:nil];
#else
  (void)file;  // the Mac's iCloud Drive reads dataless files in on access
#endif
}

// Keeps `path` (the loser of a replacement) under Backups. The run's stamp is
// one folder for the session, so a save replaced twice in it gets a numbered
// folder the second time: nothing is ever removed (as the header promises).
bool Backup(NSString* cloud, NSString* path, NSString* rel, NSString* side) {
  static NSString* stamp = [] {
    NSDateFormatter* f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd HH-mm-ss";
    return [f stringFromDate:NSDate.date];
  }();
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* base = [[cloud stringByAppendingPathComponent:@"Backups"]
      stringByAppendingPathComponent:[NSString stringWithFormat:@"%@ %@ (%@)", stamp, DeviceName(), side]];
  NSString* folder = base;
  for (uint32_t n = 2; [fm fileExistsAtPath:[folder stringByAppendingPathComponent:rel]]; n++)
    folder = [base stringByAppendingFormat:@" %u", n];
  NSString* dest = [folder stringByAppendingPathComponent:rel];
  [fm createDirectoryAtPath:dest.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil
                      error:nil];
  return [fm copyItemAtPath:path toPath:dest error:nil];
}

// Copies `from` over `to` through a temporary file next to it.
bool Replace(NSString* from, NSString* to) {
  NSFileManager* fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil
                      error:nil];
  NSString* tmp = [to stringByAppendingString:@".part"];
  [fm removeItemAtPath:tmp error:nil];
  if (![fm copyItemAtPath:from toPath:tmp error:nil]) return false;
  [fm removeItemAtPath:to error:nil];
  return [fm moveItemAtPath:tmp toPath:to error:nil];
}

std::mutex g_mu;

// Cloud copies whose content has not matched their sidecar, by rel: the
// copy (its path and claimed time) and when that copy was first seen
// unmatched. Past the grace period the copy is quarantined to Backups
// and stops blocking uploads (below); its entry then stays as a
// tombstone (quarantined) while that same copy still matches, so later
// rounds do not back it up again every grace period.
struct Unmatched {
  std::chrono::steady_clock::time_point seen;
  std::string candidate;
  double claimed = 0;
  bool quarantined = false;
};
std::map<std::string, Unmatched> g_unmatched;

std::chrono::seconds UnmatchedGrace() {
  if (const char* e = std::getenv("GTAIV_CLOUD_UNMATCHED_GRACE_SEC"); e && *e) {
    char* end = nullptr;
    const long n = std::strtol(e, &end, 10);
    if (end && *end == '\0' && n >= 0) return std::chrono::seconds(n);
  }
  return std::chrono::seconds(120);
}

// iCloud renames a folder or file two devices create at once ("user_x 2",
// "SGTA401 2"): every such name is the same save as the one without the
// number.
NSString* Canonical(NSString* rel) {
  static NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:@" [0-9]+$" options:0 error:nil];
  NSMutableArray* parts = [NSMutableArray array];
  for (NSString* p in rel.pathComponents) {
    NSString* base = p, *ext = @"";
    if ([p hasSuffix:@".json"]) {
      base = [p substringToIndex:p.length - 5];
      ext = @".json";
    }
    base = [re stringByReplacingMatchesInString:base options:0 range:NSMakeRange(0, base.length) withTemplate:@""];
    [parts addObject:[base stringByAppendingString:ext]];
  }
  return [NSString pathWithComponents:parts];
}

// One round: `down` takes newer cloud copies, `up` sends newer saves.
void Round(bool down, bool up) {
  std::lock_guard<std::mutex> lock(g_mu);
  @autoreleasepool {
    NSString* cloud = CloudDir();
    if (!cloud) return;
    NSString* cloudSaves = [cloud stringByAppendingPathComponent:@"Saves"];
    NSString* local = [DataDir() stringByAppendingPathComponent:kSavesRel];
    NSFileManager* fm = NSFileManager.defaultManager;

    // The cloud's copies of each save, under any of its names.
    NSMutableDictionary<NSString*, NSMutableArray<NSString*>*>* copies = [NSMutableDictionary dictionary];
    // Saves with a copy or sidecar not on this device yet: none goes up over it.
    NSMutableSet<NSString*>* arriving = [NSMutableSet set];
    for (NSString* rel in [fm enumeratorAtPath:cloudSaves]) {
      NSString* r = rel;
      NSString* name = r.lastPathComponent;
      if ([name hasPrefix:@"."] && [name hasSuffix:@".icloud"]) {  // a placeholder: .NAME.icloud
        r = [r.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:[name substringWithRange:NSMakeRange(1, name.length - 8)]];
        Fetch([cloudSaves stringByAppendingPathComponent:r]);
        NSString* c = Canonical(r);
        if ([c hasSuffix:@".json"]) c = [c substringToIndex:c.length - 5];
        [arriving addObject:c];
        continue;
      }
      NSString* c = Canonical(r);
      if (!IsSave(c) || !NonEmptyFile([cloudSaves stringByAppendingPathComponent:r])) continue;
      if (!copies[c]) copies[c] = [NSMutableArray array];
      [copies[c] addObject:[cloudSaves stringByAppendingPathComponent:r]];
    }
    NSMutableSet<NSString*>* rels = [NSMutableSet setWithArray:copies.allKeys];
    for (NSString* rel in [fm enumeratorAtPath:local])
      if (IsSave(rel) && [Canonical(rel) isEqualToString:rel] &&
          NonEmptyFile([local stringByAppendingPathComponent:rel]))
        [rels addObject:rel];
    for (auto it = g_unmatched.begin(); it != g_unmatched.end();)
      if (![rels containsObject:@(it->first.c_str())])
        it = g_unmatched.erase(it);
      else
        ++it;

    for (NSString* rel in rels) {
      NSString* lp = [local stringByAppendingPathComponent:rel];
      NSString* canonicalCopy = [cloudSaves stringByAppendingPathComponent:rel];
      const bool haveLocal = [fm fileExistsAtPath:lp];
      // The newest complete cloud copy.
      NSString* cp = nil;
      NSDictionary* meta = nil;
      // The newest time any of its sidecars gives, matched or not; and
      // separately the newest unmatched copy (a matched older copy must
      // not shield a newer unmatched conflict copy from quarantine).
      double claimed = 0;
      NSString* unmatchedCopy = nil;
      double unmatchedClaimed = 0;
      for (NSString* candidate in copies[rel]) {
        NSDictionary* m = CloudMeta(candidate);
        if (m && (!meta || [m[@"time"] doubleValue] > [meta[@"time"] doubleValue])) {
          meta = m;
          cp = candidate;
        } else if (!m) {
          const double st = SidecarTime(candidate);
          if (st > unmatchedClaimed) {
            unmatchedClaimed = st;
            unmatchedCopy = candidate;
          }
        }
        claimed = std::max(claimed, SidecarTime(candidate));
      }
      double lt = haveLocal ? floor(MTime(lp).timeIntervalSince1970) : 0;
      const double ct = meta ? [meta[@"time"] doubleValue] : 0;
      // A newer copy still on its way (its sidecar ahead of it, or either
      // not downloaded yet) is not sent over: it is left for the next round.
      bool waiting = [arriving containsObject:rel] || claimed > lt + 1;
      // A copy whose sidecar never matches its content (corrupt, or
      // abandoned mid-write by a device that never finished) blocks
      // uploads forever: past the grace period it is quarantined to
      // Backups and ours goes up. The grace clock belongs to that copy
      // (path and claim): a different copy arriving gets its own.
      const double blockingClaim = std::max(ct, lt);
      // Already quarantined, and still that same unmatched copy: skip the
      // backup below and keep it out of `waiting` (as the post-backup
      // computation there does), every round, until the copy changes or
      // becomes matched.
      auto tomb = g_unmatched.find(rel.UTF8String);
      const bool tombstoned = tomb != g_unmatched.end() && tomb->second.quarantined && unmatchedCopy &&
                              tomb->second.candidate == unmatchedCopy.UTF8String &&
                              tomb->second.claimed == unmatchedClaimed;
      if (tombstoned) {
        double rest = 0;
        for (NSString* candidate in copies[rel])
          if (candidate != unmatchedCopy) rest = std::max(rest, SidecarTime(candidate));
        waiting = [arriving containsObject:rel] || rest > lt + 1;
      }
      if (up && haveLocal && unmatchedCopy && unmatchedClaimed > blockingClaim + 1 && !tombstoned &&
          ![arriving containsObject:rel]) {
        const auto now = std::chrono::steady_clock::now();
        auto it = g_unmatched.find(rel.UTF8String);
        if (it == g_unmatched.end() || it->second.candidate != unmatchedCopy.UTF8String ||
            it->second.claimed != unmatchedClaimed) {
          g_unmatched[rel.UTF8String] = {now, unmatchedCopy.UTF8String, unmatchedClaimed};
        } else if (now - it->second.seen >= UnmatchedGrace()) {
          if (Backup(cloud, unmatchedCopy, rel, @"unmatched in iCloud")) {
            Say([NSString stringWithFormat:@"%@: a cloud copy never matched its sidecar; kept in Backups, "
                                            @"uploading ours",
                                         rel]);
            it->second.quarantined = true;  // tombstone: see Unmatched above
            double rest = 0;
            for (NSString* candidate in copies[rel])
              if (candidate != unmatchedCopy) rest = std::max(rest, SidecarTime(candidate));
            waiting = [arriving containsObject:rel] || rest > lt + 1;
          } else {
            Say([NSString stringWithFormat:@"%@: could not back up the unmatched cloud copy, still waiting", rel]);
          }
        }
      }
      // A matching tombstone survives even a round where the copy no
      // longer blocks; it goes only when the copy changes (the block
      // above replaces it) or becomes matched (no unmatched copy).
      if (!tombstoned && (!unmatchedCopy || unmatchedClaimed <= blockingClaim + 1 || [arriving containsObject:rel]))
        g_unmatched.erase(rel.UTF8String);
      if (down && meta && ct > lt + 1) {
        // No backup, no replacement: the local save would be the only copy.
        if (haveLocal && !Backup(cloud, lp, rel, @"replaced here")) {
          Say([NSString stringWithFormat:@"%@: could not back up the local copy, not replaced", rel]);
          continue;
        }
        if (Replace(cp, lp)) {
          [fm setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:ct]} ofItemAtPath:lp
                      error:nil];
          Say([NSString stringWithFormat:@"%@ from iCloud (%@)", rel, meta[@"device"]]);
        }
      } else if (up && haveLocal && !waiting && lt > ct + 1 && Settled(lp)) {  // Settled last: only an upload needs it
        lt = floor(MTime(lp).timeIntervalSince1970);  // settled may have waited on a fresh save
        if (lt <= ct + 1) continue;
        bool backed = true;
        if (meta) backed = Backup(cloud, cp, rel, @"replaced in iCloud");
        else if ([fm fileExistsAtPath:canonicalCopy])
          backed = Backup(cloud, canonicalCopy, rel, @"replaced in iCloud");
        if (!backed) {
          Say([NSString stringWithFormat:@"%@: could not back up the iCloud copy, not replaced", rel]);
          continue;
        }
        NSDictionary* m = @{@"time" : @(lt), @"sha256" : Sha256(lp) ?: @"", @"device" : DeviceName()};
        if (Replace(lp, canonicalCopy)) {
          // The save's own time on the copy as well: when two devices send
          // the same file before seeing each other's, iCloud keeps the one
          // modified last, the newer save; the other stays a conflict
          // version, and its sidecar no longer matching skips it.
          [fm setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:lt]}
               ofItemAtPath:canonicalCopy error:nil];
          [[NSJSONSerialization dataWithJSONObject:m options:0 error:nil]
              writeToFile:[canonicalCopy stringByAppendingString:@".json"] atomically:YES];
          Say([NSString stringWithFormat:@"%@ to iCloud", rel]);
        }
      }
    }
  }
}

std::atomic<bool> g_running{false};

}  // namespace

// Asks iCloud for every cloud copy not on this device yet and waits for
// them (at most `seconds`).
void FetchAll(double seconds) {
  NSString* cloudSaves = [CloudDir() stringByAppendingPathComponent:@"Saves"];
  NSFileManager* fm = NSFileManager.defaultManager;
  const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(long(seconds * 1000));
  for (;;) {
    int missing = 0;
    for (NSString* rel in [fm enumeratorAtPath:cloudSaves]) {
      NSString* name = rel.lastPathComponent;
      if (![name hasPrefix:@"."] || ![name hasSuffix:@".icloud"]) continue;
      NSString* real = [rel.stringByDeletingLastPathComponent
          stringByAppendingPathComponent:[name substringWithRange:NSMakeRange(1, name.length - 8)]];
      NSString* full = [cloudSaves stringByAppendingPathComponent:real];
      if (![fm fileExistsAtPath:full]) {
        missing++;
        [fm startDownloadingUbiquitousItemAtURL:[NSURL fileURLWithPath:full] error:nil];
      }
    }
    if (!missing || std::chrono::steady_clock::now() > end) return;
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
  }
}

// Before the game reads its saves: newer copies down (and any save made
// elsewhere since up). Blocking: at most about 15 s when iCloud is slow.
extern "C" void GtaivCloudSavesStart() {
  if (!On()) return;
  // (The container lookup can take a while the first time.)
  __block NSString* dir = nil;
  dispatch_semaphore_t got = dispatch_semaphore_create(0);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    dir = CloudDir();
    dispatch_semaphore_signal(got);
  });
  // Still looking after 10 s: the game starts with its own saves, and they
  // go up once the container is found.
  const bool late = dispatch_semaphore_wait(got, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0;
  // A fast nil is not the end: the rounds below keep calling CloudDir
  // (throttled there), so a container that appears later still syncs.
  if (!late && !dir) {
    Say(@"no iCloud container yet (iCloud Drive off, or not signed in): retrying in the background");
  } else if (late) {
    Say(@"the iCloud container is slow to answer: saves go up once it does");
  } else {
    FetchAll(10);
    Round(true, true);
  }
#if !TARGET_OS_OSX
  // The iPad app sent to the background may not come back: saves up then.
  [NSNotificationCenter.defaultCenter addObserverForName:@"UIApplicationDidEnterBackgroundNotification" object:nil
                                                   queue:nil usingBlock:^(NSNotification*) {
                                                     Round(false, true);  // nil CloudDir returns at once
                                                   }];
#endif
  // While the game runs: new saves up every 20 s.
  if (!g_running.exchange(true))
    std::thread([] {
      for (;;) {
        std::this_thread::sleep_for(std::chrono::seconds(20));
        Round(false, true);  // nil CloudDir returns at once (throttled retry inside)
      }
    }).detach();
}

// When the game quits (or the iPad app goes to the background).
extern "C" void GtaivCloudSavesFlush() {
  if (On()) Round(false, true);
}
