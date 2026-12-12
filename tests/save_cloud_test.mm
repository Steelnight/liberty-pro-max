// save_cloud.mm's backups: the loser of every replacement is kept under
// Backups, one file per backup (two replacements of the same save in one run
// are two folders, not one over the other). The sync itself needs iCloud or a
// device, but Backup is plain file copying, so it is exercised here.

#import <Foundation/Foundation.h>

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
