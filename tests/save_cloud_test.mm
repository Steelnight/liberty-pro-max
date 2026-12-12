// save_cloud.mm's backups: the loser of every replacement is kept under
// Backups, one file per backup (two replacements of the same save in one run
// are two folders, not one over the other). The sync itself needs iCloud or a
// device, but Backup is plain file copying, so it is exercised here.

#import <Foundation/Foundation.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>

#import "../src/save_cloud.mm"

namespace {

int g_failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "ok" : "FAIL", what);
  if (!ok) g_failures++;
}

// Every regular file below dir, its contents.
NSArray<NSString*>* FilesBelow(NSString* dir) {
  NSMutableArray<NSString*>* out = [NSMutableArray array];
  NSDirectoryEnumerator* e = [NSFileManager.defaultManager enumeratorAtPath:dir];
  for (NSString* rel in e)
    if ([rel.pathExtension isEqualToString:@"save"])
      [out addObject:[NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:rel]
                                             encoding:NSUTF8StringEncoding
                                                error:nil]];
  return out;
}

}  // namespace

int main() {
  @autoreleasepool {
    char root[] = "/tmp/gtaiv-save-cloud-test.XXXXXX";
    if (!mkdtemp(root)) {
      std::perror("mkdtemp");
      return 1;
    }
    NSString* base = @(root);
    NSString* cloud = [base stringByAppendingPathComponent:@"cloud"];
    NSString* save = [base stringByAppendingPathComponent:@"SGTA400.save"];
    [NSFileManager.defaultManager createDirectoryAtPath:cloud withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    // The same save replaced twice in one run (an autosave, then another):
    // both losers kept.
    for (const char* body : {"first", "second"}) {
      [@(body) writeToFile:save atomically:YES encoding:NSUTF8StringEncoding error:nil];
      Check(Backup(cloud, save, @"user_x/SGTA400.save", @"replaced in iCloud"),
            "the backup is copied");
    }
    // The syncs' non-empty rule: a real save counts, an empty one, a
    // folder, and a missing path do not.
    Check(NonEmptyFile(save), "a file with content counts");
    [@"" writeToFile:[save stringByAppendingString:@".empty"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Check(!NonEmptyFile([save stringByAppendingString:@".empty"]), "an empty file does not count");
    Check(!NonEmptyFile(cloud), "a folder does not count");
    Check(!NonEmptyFile([base stringByAppendingPathComponent:@"missing"]), "a missing path does not count");
    // Settled: a future-dated save (a clock-ahead writer's) settles
    // quickly instead of waiting out an age it can never reach; a fresh
    // one settles once its time stops moving.
    {
      NSString* timed = [base stringByAppendingPathComponent:@"timed.save"];
      [@"x" writeToFile:timed atomically:YES encoding:NSUTF8StringEncoding error:nil];
      NSDate* future = [NSDate dateWithTimeIntervalSinceNow:3600];
      [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate : future} ofItemAtPath:timed error:nil];
      auto t0 = std::chrono::steady_clock::now();
      Check(Settled(timed), "a future-dated save settles");
      Check(std::chrono::steady_clock::now() - t0 < std::chrono::milliseconds(1500),
            "without waiting for its age to reach 2 s");
      [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate : NSDate.date} ofItemAtPath:timed error:nil];
      t0 = std::chrono::steady_clock::now();
      Check(Settled(timed), "a fresh stable save settles");
      Check(std::chrono::steady_clock::now() - t0 >= std::chrono::milliseconds(1800),
            "after its time stops moving");
    }

    // A cloud copy whose sidecar never matches: uploads wait for it, but
    // past the grace period it is quarantined to Backups and ours goes up.
    {
      NSString* cloudRoot = [base stringByAppendingPathComponent:@"cloudsync"];
      NSString* xdg = [base stringByAppendingPathComponent:@"xdg"];
      NSString* localSaves = [[xdg stringByAppendingPathComponent:@"gtaiv"] stringByAppendingPathComponent:kSavesRel];
      NSString* lp = [localSaves stringByAppendingPathComponent:@"user_x/SGTA400"];
      [NSFileManager.defaultManager createDirectoryAtPath:lp.stringByDeletingLastPathComponent
                                              withIntermediateDirectories:YES attributes:nil error:nil];
      [@"local-body" writeToFile:lp atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:1700000000]}
                                       ofItemAtPath:lp error:nil];
      NSString* cp = [[cloudRoot stringByAppendingPathComponent:@"Saves"] stringByAppendingPathComponent:@"user_x/SGTA400"];
      [NSFileManager.defaultManager createDirectoryAtPath:cp.stringByDeletingLastPathComponent
                                              withIntermediateDirectories:YES attributes:nil error:nil];
      [@"cloud-partial" writeToFile:cp atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [@"{\"time\":1700003600,\"sha256\":\"0000\",\"device\":\"Other\"}"
          writeToFile:[cp stringByAppendingString:@".json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      setenv("GTAIV_ICLOUD_DIR", cloudRoot.UTF8String, 1);
      setenv("XDG_DATA_HOME", xdg.UTF8String, 1);
      setenv("GTAIV_CLOUD_UNMATCHED_GRACE_SEC", "0", 1);
      Round(true, true);
      Check([@"cloud-partial" isEqualToString:[NSString stringWithContentsOfFile:cp encoding:NSUTF8StringEncoding error:nil]],
            "the unmatched copy blocks the first round");
      Round(true, true);
      Check([@"local-body" isEqualToString:[NSString stringWithContentsOfFile:cp encoding:NSUTF8StringEncoding error:nil]],
            "past the grace period ours goes up");
      Check(CloudMeta(cp) != nil, "and its sidecar matches again");
      BOOL quarantined = NO;
      NSString* backupsDir = [cloudRoot stringByAppendingPathComponent:@"Backups"];
      for (NSString* rel in [NSFileManager.defaultManager enumeratorAtPath:backupsDir]) {
        NSString* body = [NSString stringWithContentsOfFile:[backupsDir stringByAppendingPathComponent:rel]
                                                   encoding:NSUTF8StringEncoding error:nil];
        if ([body isEqualToString:@"cloud-partial"]) quarantined = YES;
      }
      Check(quarantined, "the unmatched copy was quarantined to Backups");
    }

    Check(!Settled([base stringByAppendingPathComponent:@"missing.save"]), "a missing file is not settled");
    setenv("GTAIV_CLOUD_UNMATCHED_GRACE_SEC", "abc", 1);
    Check(UnmatchedGrace() == std::chrono::seconds(120), "a nonsense grace falls back to 120 s");
    setenv("GTAIV_CLOUD_UNMATCHED_GRACE_SEC", "0", 1);

    // A newer unmatched conflict copy beside an older matched one: the
    // matched copy must not shield it from quarantine forever.
    {
      NSString* cloudRoot = [base stringByAppendingPathComponent:@"cloudsync2"];
      NSString* xdg = [base stringByAppendingPathComponent:@"xdg2"];
      NSString* localSaves = [[xdg stringByAppendingPathComponent:@"gtaiv"] stringByAppendingPathComponent:kSavesRel];
      NSString* lp = [localSaves stringByAppendingPathComponent:@"user_x/SGTA400"];
      [NSFileManager.defaultManager createDirectoryAtPath:lp.stringByDeletingLastPathComponent
                                              withIntermediateDirectories:YES attributes:nil error:nil];
      [@"local-newer" writeToFile:lp atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:1700001800]}
                                       ofItemAtPath:lp error:nil];
      NSString* saves = [cloudRoot stringByAppendingPathComponent:@"Saves/user_x"];
      NSString* matched = [saves stringByAppendingPathComponent:@"SGTA400"];
      NSString* conflict = [saves stringByAppendingPathComponent:@"SGTA400 2"];
      [NSFileManager.defaultManager createDirectoryAtPath:saves withIntermediateDirectories:YES attributes:nil error:nil];
      [@"cloud-matched" writeToFile:matched atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [@"cloud-partial" writeToFile:conflict atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [[NSString stringWithFormat:@"{\"time\":1700003600,\"sha256\":\"%@\",\"device\":\"Other\"}", Sha256(matched)]
          writeToFile:[conflict stringByAppendingString:@".json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [[NSString stringWithFormat:@"{\"time\":1700000000,\"sha256\":\"%@\",\"device\":\"Other\"}", Sha256(matched)]
          writeToFile:[matched stringByAppendingString:@".json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
      setenv("GTAIV_ICLOUD_DIR", cloudRoot.UTF8String, 1);
      setenv("XDG_DATA_HOME", xdg.UTF8String, 1);
      Round(true, true);  // first sighting: the conflict copy blocks
      Check([@"cloud-matched" isEqualToString:[NSString stringWithContentsOfFile:matched encoding:NSUTF8StringEncoding error:nil]],
            "the first round waits on the unmatched copy");
      Round(true, true);
      Check([@"local-newer" isEqualToString:[NSString stringWithContentsOfFile:matched encoding:NSUTF8StringEncoding error:nil]],
            "the unmatched conflict copy no longer blocks the upload");
      BOOL quarantined = NO;
      NSString* backupsDir = [cloudRoot stringByAppendingPathComponent:@"Backups"];
      for (NSString* rel in [NSFileManager.defaultManager enumeratorAtPath:backupsDir]) {
        NSString* body = [NSString stringWithContentsOfFile:[backupsDir stringByAppendingPathComponent:rel]
                                                   encoding:NSUTF8StringEncoding error:nil];
        if ([body isEqualToString:@"cloud-partial"]) quarantined = YES;
      }
      Check(quarantined, "the conflict copy was quarantined");
      // The conflict copy stays in iCloud unmatched: later rounds must
      // not back it up again (a duplicate every grace period).
      Round(true, true);
      Round(true, true);
      int quarantinedCopies = 0;
      for (NSString* rel in [NSFileManager.defaultManager enumeratorAtPath:backupsDir]) {
        NSString* body = [NSString stringWithContentsOfFile:[backupsDir stringByAppendingPathComponent:rel]
                                                    encoding:NSUTF8StringEncoding error:nil];
        if ([body isEqualToString:@"cloud-partial"]) quarantinedCopies++;
      }
      Check(quarantinedCopies == 1, "later rounds do not back up the quarantined copy again");
    }

    NSArray<NSString*>* kept = FilesBelow([cloud stringByAppendingPathComponent:@"Backups"]);
    Check(kept.count == 2 && [kept containsObject:@"first"] && [kept containsObject:@"second"],
          "two replacements of one save leave two backups, the first not removed");
    [NSFileManager.defaultManager removeItemAtPath:base error:nil];
  }
  if (g_failures) {
    std::fprintf(stderr, "%d failure(s)\n", g_failures);
    return 1;
  }
  std::puts("save_cloud: ok");
  return 0;
}
