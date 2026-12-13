// launcher_options (src/launcher_options.h): the Extras, their defaults,
// the lists they stay out of, what the Mac launcher clears once when it
// moves to storing only changed options, the sharpening and the console
// gamma as the runtime gets them, and the episodes' note for a game folder
// on disk.

#include "launcher_options.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

namespace {

int g_failures = 0;

void Expect(bool ok, const char* what, int line) {
  if (ok) return;
  std::fprintf(stderr, "launcher_options_test.mm:%d: FAILED: %s\n", line, what);
  g_failures++;
}
#define EXPECT(x) Expect((x), #x, __LINE__)

const Fix* Find(NSString* key) {
  for (const Fix& f : kFixes)
    if ([f.key isEqualToString:key]) return &f;
  return nullptr;
}

// The iPad's and iPhone's Extras, in the order shown: off, but the
// episodes' own radio songs. Spatial Audio is an extra of the Mac's only,
// on by default. Local achievements are off until turned on.
void TestExtras() {
  NSArray<NSString*>* want = @[
    @"Episodes", @"EpisodeRadioOwn", @"TurnIndicators", @"TurnIndicatorsManual", @"RouteIndicators", @"PadIcons",
    @"NowPlaying", @"PadFeedback", @"PhoneCheats", @"PlayerFullDamage", @"Achievements"
  ];
  const Fix* spatial = Find(@"SpatialAudio");
  EXPECT(spatial && spatial->extra && spatial->on && !spatial->hidden);
  EXPECT(spatial && !IpadExtraShown(*spatial));
  EXPECT(ExtraCount() == NSInteger(want.count));
  for (NSInteger i = 0; i < ExtraCount() && i < NSInteger(want.count); i++) {
    const Fix& f = ExtraAt(i);
    EXPECT([f.key isEqualToString:want[i]]);
    EXPECT(f.on == [f.key isEqualToString:@"EpisodeRadioOwn"]);
    EXPECT(!f.hidden);
  }
}

// Extras are on neither the Advanced tab nor the iPad's Fixes list.
void TestListsApart() {
  NSInteger advanced = 0, ipad = 0;
  for (const Fix& f : kFixes) {
    if (f.extra) {
      EXPECT(!AdvancedFixShown(f));
      EXPECT(!IpadFixShown(f));
    }
    advanced += AdvancedFixShown(f);
    ipad += IpadFixShown(f);
  }
  EXPECT(ShownFixCount() == ipad);
  EXPECT(ipad == advanced - 2);  // the Mac's RunInBackground and BundledFusionFix
  for (NSInteger i = 0; i < ShownFixCount(); i++) EXPECT(!ShownFix(i).extra);
  // Each key once.
  NSMutableSet* keys = [NSMutableSet set];
  for (const Fix& f : kFixes) {
    EXPECT(![keys containsObject:f.key]);
    [keys addObject:f.key];
  }
}

// The defaults registered for every option.
void TestDefaults() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.unused"];
  RegisterDefaults(d);
  NSDictionary* defaults = [d volatileDomainForName:NSRegistrationDomain];
  EXPECT([defaults[@"Episodes"] isEqual:@NO]);
  EXPECT([defaults[@"PhoneCheats"] isEqual:@NO]);
  EXPECT([defaults[@"PlayerFullDamage"] isEqual:@NO]);
  EXPECT([defaults[@"EpisodeRadioOwn"] isEqual:@YES]);
  EXPECT([defaults[kModsKey] isEqual:@YES]);
  EXPECT([defaults[kSystemLanguageKey] isEqual:@YES]);  // the game in the system's language
  for (NSString* k in DefaultsTurnedOff()) {
    EXPECT(Find(k) != nullptr);
    EXPECT(Find(k) && !Find(k)->on);
  }
}

// The Apple TV's own, over those: with no settings screen there, the
// episodes are on; the phone cheats and the episodes' radio stay as
// everywhere. (The registration domain is the process's: this runs last.)
void TestTvDefaults() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.unused"];
  RegisterDefaults(d);
  // Every key it sets is an option's: one RegisterDefaults registers, read
  // before TvDefaults is registered over them.
  NSDictionary* table = [[d volatileDomainForName:NSRegistrationDomain] copy];
  for (NSString* k in TvDefaults()) EXPECT(table[k] != nil);
  EXPECT([table[@"Episodes"] isEqual:@NO]);
  [d registerDefaults:TvDefaults()];
  EXPECT([d boolForKey:@"Episodes"]);
  EXPECT(![d boolForKey:@"PhoneCheats"]);
  EXPECT([d boolForKey:@"EpisodeRadioOwn"]);
  EXPECT(TvDefaults()[@"PhoneCheats"] == nil);
  EXPECT(TvDefaults()[@"EpisodeRadioOwn"] == nil);
}

// The sharpening: its key kept from when it was TAA's (the players'
// choices stay), medium by default, each level's amount in
// RECOMP_SHARPNESS whatever the anti-aliasing, and which anti-aliasing
// choices it applies to (the option greyed for the others).
void TestSharpening() {
  EXPECT([kTaaSharpeningKey isEqualToString:@"TaaSharpening"]);
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.sharpening"];
  [d removePersistentDomainForName:@"launcher_options_test.sharpening"];
  RegisterDefaults(d);
  EXPECT([d integerForKey:kTaaSharpeningKey] == 2);
  const char* want[] = {"0", "0.5", "0.75", "0.9"};
  for (NSInteger aa : {0, 1, 2, 3, 4})
    for (NSInteger level = 0; level < 4; level++) {
      [d setInteger:aa forKey:kAntiAliasingKey];
      [d setInteger:level forKey:kTaaSharpeningKey];
      unsetenv("RECOMP_SHARPNESS");
      ApplyOptions(d);
      const char* got = std::getenv("RECOMP_SHARPNESS");
      EXPECT(got && std::strcmp(got, want[level]) == 0);
    }
  EXPECT(std::strcmp(SharpnessFor(-1), "0") == 0);
  EXPECT(std::strcmp(SharpnessFor(9), "0.9") == 0);
  EXPECT(!SharpeningApplies(0));  // off
  EXPECT(!SharpeningApplies(1));  // SMAA
  EXPECT(SharpeningApplies(2));   // MetalFX
  EXPECT(SharpeningApplies(3));   // TAA
  EXPECT(SharpeningApplies(4));   // SMAA + MetalFX spatial
  [d removePersistentDomainForName:@"launcher_options_test.sharpening"];
}

// The console gamma: off by default (the variable unset), the Xbox 360's
// curve (sRGB decoded, BT.709 encoded) or the PS3's (a power of 1.2) in
// RECOMP_OUTPUT_CURVE whatever the anti-aliasing; out of range clamped.
void TestConsoleGamma() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.gamma"];
  [d removePersistentDomainForName:@"launcher_options_test.gamma"];
  RegisterDefaults(d);
  EXPECT([kConsoleGammaKey isEqualToString:@"ConsoleGamma"]);
  EXPECT([d integerForKey:kConsoleGammaKey] == 0);
  const char* want[] = {nullptr, "bt709", "1.2"};
  for (NSInteger aa : {0, 1, 2, 3, 4})
    for (NSInteger mode = 0; mode < 3; mode++) {
      [d setInteger:aa forKey:kAntiAliasingKey];
      [d setInteger:mode forKey:kConsoleGammaKey];
      setenv("RECOMP_OUTPUT_CURVE", "stale", 1);
      ApplyOptions(d);
      const char* got = std::getenv("RECOMP_OUTPUT_CURVE");
      EXPECT(want[mode] ? got && std::strcmp(got, want[mode]) == 0 : got == nullptr);
    }
  [d setInteger:9 forKey:kConsoleGammaKey];
  ApplyOptions(d);
  EXPECT(std::getenv("RECOMP_OUTPUT_CURVE") && std::strcmp(std::getenv("RECOMP_OUTPUT_CURVE"), "1.2") == 0);
  [d setInteger:-1 forKey:kConsoleGammaKey];
  ApplyOptions(d);
  EXPECT(std::getenv("RECOMP_OUTPUT_CURVE") == nullptr);
  [d removePersistentDomainForName:@"launcher_options_test.gamma"];
}

// MetalFX's resolution: the codes stored by earlier versions keep their
// scales (0-3), the list ordered by size with every code once, and
// RECOMP_RENDER_SCALE set from the code; 4 the player's own percent.
void TestMetalFXScales() {
  EXPECT(std::strcmp(RenderScaleFor(0), "1.0") == 0);
  EXPECT(std::strcmp(RenderScaleFor(1), "0.67") == 0);
  EXPECT(std::strcmp(RenderScaleFor(2), "0.58") == 0);
  EXPECT(std::strcmp(RenderScaleFor(3), "0.5") == 0);
  EXPECT(std::strcmp(RenderScaleFor(42), "1.0") == 0);
  EXPECT(kMetalFXCustomScale == 4);
  double last = 2;
  NSMutableSet* codes = [NSMutableSet set];
  for (const MetalFXScaleChoice& c : kMetalFXScales) {
    EXPECT(std::atof(c.scale) < last);
    last = std::atof(c.scale);
    [codes addObject:@(c.code)];
  }
  EXPECT(codes.count == std::size(kMetalFXScales));
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.metalfx"];
  [d removePersistentDomainForName:@"launcher_options_test.metalfx"];
  RegisterDefaults(d);
  for (NSInteger aa : {2, 4})
    for (const MetalFXScaleChoice& c : kMetalFXScales) {
      [d setInteger:aa forKey:kAntiAliasingKey];
      [d setInteger:c.code forKey:kMetalFXScaleKey];
      unsetenv("RECOMP_RENDER_SCALE");
      ApplyOptions(d);
      const char* got = std::getenv("RECOMP_RENDER_SCALE");
      EXPECT(got && std::strcmp(got, c.scale) == 0);
    }
  // The player's own: 85% by default, whole percents within 50-100.
  EXPECT([d integerForKey:kMetalFXCustomScaleKey] == 85);
  [d setInteger:4 forKey:kAntiAliasingKey];
  [d setInteger:kMetalFXCustomScale forKey:kMetalFXScaleKey];
  for (auto [percent, want] : {std::pair<NSInteger, const char*>{85, "0.85"}, {72, "0.72"}, {100, "1.00"},
                               {50, "0.50"}, {20, "0.50"}, {140, "1.00"}}) {
    [d setInteger:percent forKey:kMetalFXCustomScaleKey];
    ApplyOptions(d);
    const char* got = std::getenv("RECOMP_RENDER_SCALE");
    EXPECT(got && std::strcmp(got, want) == 0);
  }
  for (const MetalFXScaleChoice& c : kMetalFXScales) EXPECT(c.code != kMetalFXCustomScale);
  // Without MetalFX a stale scale (from the shell or an earlier choice)
  // must not reach the game, whatever the stored choice's value.
  for (NSInteger aa : {0, 1, 3, 7}) {
    setenv("RECOMP_RENDER_SCALE", "0.85", 1);
    [d setInteger:aa forKey:kAntiAliasingKey];
    ApplyOptions(d);
    EXPECT(std::getenv("RECOMP_RENDER_SCALE") == nullptr);
  }
  [d removePersistentDomainForName:@"launcher_options_test.metalfx"];
}

// The colour filter: unset by default (the game's, or natural with ray
// tracing, the game decides), natural and cool when chosen.
void TestColourFilter() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.colour"];
  [d removePersistentDomainForName:@"launcher_options_test.colour"];
  RegisterDefaults(d);
  EXPECT([kColourFilterKey isEqualToString:@"ColourFilter"]);
  EXPECT([d integerForKey:kColourFilterKey] == 0);
  const char* want[] = {nullptr, "natural", "cool"};
  for (NSInteger mode = 0; mode < 3; mode++) {
    [d setInteger:mode forKey:kColourFilterKey];
    setenv("GTAIV_COLOUR_FILTER", "stale", 1);
    ApplyOptions(d);
    const char* got = std::getenv("GTAIV_COLOUR_FILTER");
    EXPECT(want[mode] ? got && std::strcmp(got, want[mode]) == 0 : got == nullptr);
  }
  [d setInteger:9 forKey:kColourFilterKey];
  ApplyOptions(d);
  EXPECT(std::getenv("GTAIV_COLOUR_FILTER") && std::strcmp(std::getenv("GTAIV_COLOUR_FILTER"), "cool") == 0);
  [d removePersistentDomainForName:@"launcher_options_test.colour"];
}

// The Mac frame limit: each choice sets GTAIV_FPS_LIMIT, and Off unsets
// it (a value from the shell must not reach the game).
void TestFrameLimit() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.framelimit"];
  [d removePersistentDomainForName:@"launcher_options_test.framelimit"];
  RegisterDefaults(d);
  EXPECT([kFrameLimitKey isEqualToString:@"FrameLimit"]);
  EXPECT([d integerForKey:kFrameLimitKey] == 0);
  const char* want[] = {nullptr, "30", "60", "120"};
  for (NSInteger mode = 0; mode < 4; mode++) {
    [d setInteger:mode forKey:kFrameLimitKey];
    setenv("GTAIV_FPS_LIMIT", "stale", 1);
    ApplyOptions(d);
    const char* got = std::getenv("GTAIV_FPS_LIMIT");
    EXPECT(want[mode] ? got && std::strcmp(got, want[mode]) == 0 : got == nullptr);
  }
  [d setInteger:9 forKey:kFrameLimitKey];
  ApplyOptions(d);
  EXPECT(std::getenv("GTAIV_FPS_LIMIT") && std::strcmp(std::getenv("GTAIV_FPS_LIMIT"), "120") == 0);
  [d setInteger:-1 forKey:kFrameLimitKey];
  setenv("GTAIV_FPS_LIMIT", "stale", 1);
  ApplyOptions(d);
  EXPECT(std::getenv("GTAIV_FPS_LIMIT") == nullptr);
  unsetenv("GTAIV_FPS_LIMIT");
  [d removePersistentDomainForName:@"launcher_options_test.framelimit"];
}

// Frame generation: off by default and written always (a value from the
// shell does not reach the game with it off); lower latency sets 2 frames
// in flight, only with frame generation on (otherwise the runtime's own).
void TestFrameGen() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.framegen"];
  [d removePersistentDomainForName:@"launcher_options_test.framegen"];
  RegisterDefaults(d);
  EXPECT([kFrameGenKey isEqualToString:@"FrameGeneration"]);
  EXPECT([kFrameGenLowLatencyKey isEqualToString:@"FrameGenerationLowLatency"]);
  EXPECT([d integerForKey:kFrameGenKey] == 0);
  EXPECT(![d boolForKey:kFrameGenLowLatencyKey]);
  const char* want[] = {"off", "metalfx", "metalfx-full"};
  for (NSInteger mode = 0; mode < 3; mode++)
    for (BOOL low : {NO, YES}) {
      [d setInteger:mode forKey:kFrameGenKey];
      [d setBool:low forKey:kFrameGenLowLatencyKey];
      setenv("RECOMP_FRAMEGEN", "stale", 1);
      unsetenv("RECOMP_FRAMES_IN_FLIGHT");
      unsetenv("GTAIV_FPS_REPORT");
      ApplyOptions(d);
      const char* got = std::getenv("RECOMP_FRAMEGEN");
      EXPECT(got && std::strcmp(got, want[mode]) == 0);
      const char* in_flight = std::getenv("RECOMP_FRAMES_IN_FLIGHT");
      EXPECT(mode && low ? in_flight && std::strcmp(in_flight, "2") == 0 : in_flight == nullptr);
      EXPECT(mode ? std::getenv("GTAIV_FPS_REPORT") != nullptr : std::getenv("GTAIV_FPS_REPORT") == nullptr);
    }
  EXPECT(std::strcmp(FrameGenFor(9), "off") == 0);
  // The mode in force, not the stored one: stored on with low latency on
  // an unsupported machine (the Mac passes effective mode 0) exports
  // nothing frame-generated, and stale values do not survive.
  [d setInteger:2 forKey:kFrameGenKey];
  [d setBool:YES forKey:kFrameGenLowLatencyKey];
  setenv("RECOMP_FRAMES_IN_FLIGHT", "2", 1);
  unsetenv("GTAIV_FPS_REPORT");
  ApplyOptions(d, 0);
  EXPECT(std::strcmp(std::getenv("RECOMP_FRAMEGEN"), "off") == 0);
  EXPECT(std::getenv("RECOMP_FRAMES_IN_FLIGHT") == nullptr);
  EXPECT(std::getenv("GTAIV_FPS_REPORT") == nullptr);
  // Effective on: the vsync and frame-limit choices written earlier in
  // ApplyOptions are removed again (frame generation sets both itself).
  [d setInteger:1 forKey:kVsyncKey];       // on
  [d setInteger:2 forKey:kFrameLimitKey];  // 60 fps
  ApplyOptions(d, 2);
  EXPECT(std::strcmp(std::getenv("RECOMP_FRAMEGEN"), "metalfx-full") == 0);
  EXPECT(std::getenv("GTAIV_VSYNC") == nullptr);
  EXPECT(std::getenv("GTAIV_FPS_LIMIT") == nullptr);
  unsetenv("RECOMP_FRAMEGEN");
  unsetenv("RECOMP_FRAMES_IN_FLIGHT");
  unsetenv("GTAIV_FPS_REPORT");
  [d removePersistentDomainForName:@"launcher_options_test.framegen"];
}

// Network play: an empty name or host list unsets the variable (a value
// from the shell must not reach the game), the name is capped at the 15
// letters the game shows, and the hosts pass through whole.
void TestNetworkPlay() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.network"];
  [d removePersistentDomainForName:@"launcher_options_test.network"];
  RegisterDefaults(d);
  EXPECT([kNetNameKey isEqualToString:@"NetworkName"]);
  EXPECT([kNetHostsKey isEqualToString:@"NetworkHosts"]);
  setenv("GTAIV_NET_NAME", "stale", 1);
  setenv("GTAIV_NET_HOSTS", "stale", 1);
  ApplyOptions(d);
  EXPECT(std::getenv("GTAIV_NET_NAME") == nullptr);
  EXPECT(std::getenv("GTAIV_NET_HOSTS") == nullptr);
  [d setObject:@"12345678901234567890" forKey:kNetNameKey];
  [d setObject:@"100.101.102.103, 100.101.102.104" forKey:kNetHostsKey];
  ApplyOptions(d);
  EXPECT(std::strcmp(std::getenv("GTAIV_NET_NAME"), "123456789012345") == 0);
  EXPECT(std::strcmp(std::getenv("GTAIV_NET_HOSTS"), "100.101.102.103, 100.101.102.104") == 0);
  [d setObject:@"  ABBA  " forKey:kNetNameKey];
  ApplyOptions(d);
  EXPECT(std::strcmp(std::getenv("GTAIV_NET_NAME"), "ABBA") == 0);
  // A cut inside an emoji's surrogate pair must not reach setenv (its
  // UTF-8 form does not exist): the half pair is dropped with the rest.
  [d setObject:[NSString stringWithUTF8String:"12345678901234\xF0\x9F\x98\x80x"] forKey:kNetNameKey];
  ApplyOptions(d);
  EXPECT(std::strcmp(std::getenv("GTAIV_NET_NAME"), "12345678901234") == 0);
  // A lone surrogate anywhere (here inside the kept length) has no UTF-8
  // form: the variable is unset rather than crashing setenv.
  const unichar lone[] = {'A', 0xD800, 'B'};
  [d setObject:[NSString stringWithCharacters:lone length:3] forKey:kNetNameKey];
  setenv("GTAIV_NET_NAME", "stale", 1);
  ApplyOptions(d);
  EXPECT(std::getenv("GTAIV_NET_NAME") == nullptr);
  unsetenv("GTAIV_NET_NAME");
  unsetenv("GTAIV_NET_HOSTS");
  [d removePersistentDomainForName:@"launcher_options_test.network"];
}

bool Has(NSArray* a, NSString* k) { return [a containsObject:k]; }

void TestLauncherLanguage() {
  NSString* suite = [@"launcher_options_test.language." stringByAppendingString:NSUUID.UUID.UUIDString];
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:suite];
  RegisterDefaults(d);
  EXPECT(LauncherLanguageIndex(d) == 0);
  [d setBool:NO forKey:kSystemLanguageKey];
  EXPECT(LauncherLanguageIndex(d) == 1);  // migrate the old English-only preference
  [d setObject:@"system" forKey:kGameLanguageKey];
  EXPECT(LauncherLanguageIndex(d) == 0);  // a new choice supersedes the legacy boolean

  auto envIs = [](const char* key, const char* value) {
    const char* got = std::getenv(key);
    return got && std::strcmp(got, value) == 0;
  };
  const char* ids[] = {"", "0x0409", "0x040C", "0x0407", "0x0410", "0x0C0A", "0x0419"};
  NSArray<NSString*>* titles = @[
    @"Same as the system", @"English", @"French", @"German", @"Italian", @"Spanish", @"Russian"
  ];
  EXPECT([LauncherLanguageTitles() isEqualToArray:titles]);
  for (NSInteger i = 1; i < 7; ++i) {
    [d setObject:LauncherLanguageCode(i) forKey:kGameLanguageKey];
    ApplyOptions(d);
    ApplyLauncherLanguage(d);
    EXPECT(LauncherLanguageIndex(d) == i);
    EXPECT(envIs("GTAIV_LANG_ID", ids[i]));
    EXPECT(envIs("GTAIV_SYSTEM_LANGUAGE", "0"));
    EXPECT(envIs("GTAIV_LAUNCHER_LANGUAGE", "1"));
  }
  EXPECT([LauncherLanguageCode(6) isEqualToString:@"ru"]);
  // Returning from a manual choice must not leave Russian forced in the
  // environment passed to the next game process.
  [d setObject:@"system" forKey:kGameLanguageKey];
  ApplyLauncherLanguage(d);
  EXPECT(std::getenv("GTAIV_LANG_ID") == nullptr);
  EXPECT(std::getenv("GTAIV_LAUNCHER_LANGUAGE") == nullptr);
  EXPECT(envIs("GTAIV_SYSTEM_LANGUAGE", "1"));
  // An external diagnostic override remains supported in automatic mode.
  setenv("GTAIV_LANG_ID", "0x040C", 1);
  ApplyLauncherLanguage(d);
  EXPECT(envIs("GTAIV_LANG_ID", "0x040C"));
  for (id invalid in @[ @"unknown", @42 ]) {
    [d setObject:invalid forKey:kGameLanguageKey];
    EXPECT(LauncherLanguageIndex(d) == 0);
  }
  unsetenv("GTAIV_LANG_ID");
  [d removePersistentDomainForName:suite];
}

// Ray tracing: off unless the launcher's choice says otherwise, whatever a
// shell's GTAIV_RT says; a stored value that is no choice is off.
void TestRayTracing() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.rays"];
  [d removePersistentDomainForName:@"launcher_options_test.rays"];
  RegisterDefaults(d);
  auto applied = [&] {
    ApplyOptions(d);
    const char* e = std::getenv("GTAIV_RT");
    return std::string(e ? e : "(unset)");
  };
  setenv("GTAIV_RT", "reflections", 1);
  EXPECT(RayTracingIndex(d) == 0);
  EXPECT(applied() == "off");
  const struct {
    NSInteger stored;
    const char* want;
  } kCases[] = {{0, "off"}, {1, "shadows"}, {2, "reflections"}, {3, "off"}, {-1, "off"}, {5, "off"}};
  for (const auto& c : kCases) {
    setenv("GTAIV_RT", "shadows", 1);
    [d setInteger:c.stored forKey:kRayTracingKey];
    EXPECT(applied() == c.want);
  }
  [d removePersistentDomainForName:@"launcher_options_test.rays"];
}

// The denoiser's default (ApplyOptions): on only when the shell is silent,
// ray tracing is on and MetalFX upscales; a shell '1' or '0' always wins.
void TestDenoiserDefault() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.denoise"];
  [d removePersistentDomainForName:@"launcher_options_test.denoise"];
  RegisterDefaults(d);
  // The shared core both paths use: an explicit value wins, unset or
  // empty defaults to ray tracing on under upscaling.
  EXPECT(DenoiserOnCore("1", false, false));
  EXPECT(!DenoiserOnCore("0", true, true));
  EXPECT(!DenoiserOnCore("x", true, true));  // any other non-empty value: off
  EXPECT(DenoiserOnCore(nullptr, true, true));
  EXPECT(DenoiserOnCore("", true, true));
  EXPECT(!DenoiserOnCore(nullptr, true, false));
  EXPECT(!DenoiserOnCore(nullptr, false, true));
  EXPECT(!DenoiserOnCore("", false, false));
  auto applied = [&] {
    ApplyOptions(d);
    const char* e = std::getenv("GTAIV_RT_DENOISE");
    return std::string(e ? e : "(unset)");
  };
  auto set = [&](NSInteger rt, NSInteger aa, NSInteger scale, NSInteger percent) {
    [d setInteger:rt forKey:kRayTracingKey];
    [d setInteger:aa forKey:kAntiAliasingKey];
    [d setInteger:scale forKey:kMetalFXScaleKey];
    [d setInteger:percent forKey:kMetalFXCustomScaleKey];
  };
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 2, 1, 85);
  EXPECT(applied() == "1");  // MetalFX, quality tier: upscaling
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 4, 3, 85);
  EXPECT(applied() == "1");  // SMAA + MetalFX spatial, performance tier
  unsetenv("GTAIV_RT_DENOISE");
  set(2, 2, kMetalFXCustomScale, 85);
  EXPECT(applied() == "1");  // the player's own 85%
  unsetenv("GTAIV_RT_DENOISE");
  set(2, 2, kMetalFXCustomScale, 99);
  EXPECT(applied() == "1");  // the player's own 99%: still upscaling
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 2, 0, 85);
  EXPECT(applied() == "(unset)");  // native: no upscaling
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 2, kMetalFXCustomScale, 100);
  EXPECT(applied() == "(unset)");  // the player's own at native
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 3, 1, 85);
  EXPECT(applied() == "(unset)");  // TAA: the scale does not apply
  unsetenv("GTAIV_RT_DENOISE");
  set(0, 2, 1, 85);
  EXPECT(applied() == "(unset)");  // ray tracing off
  setenv("GTAIV_RT_DENOISE", "0", 1);
  set(1, 2, 1, 85);
  EXPECT(applied() == "0");  // an explicit 0 wins over the default
  setenv("GTAIV_RT_DENOISE", "1", 1);
  set(0, 3, 0, 100);
  EXPECT(applied() == "1");  // an explicit 1 wins outright
  setenv("GTAIV_RT_DENOISE", "", 1);
  set(1, 2, 1, 85);
  EXPECT(applied() == "1");  // an empty shell value is unset: the default applies
  unsetenv("GTAIV_RT_DENOISE");
  [d removePersistentDomainForName:@"launcher_options_test.denoise"];
}

// The denoiser's input scale: 0.75 only at native resolution with the
// denoiser on and no value of the player's own; an explicit value, the
// denoiser off, or MetalFX upscaling (the input already reduced) leave
// RECOMP_RT_DENOISE_SCALE alone (the vendor's full-size default). Empty
// counts as unset, as for GTAIV_RT_DENOISE. Through ApplyOptions too: at
// native the denoiser is on only when asked ('1'), under upscaling by
// default — and there the scale stays unset however the denoiser got on.
// A scale this launcher filled does not survive the next launch in the
// same process (native, then upscaling); a shell-set one does.
void TestDenoiseScaleDefault() {
  auto scaleIs = [](const char* env_scale, bool denoiser_on, bool upscaling, const char* want) {
    const char* got = DenoiseScaleDefault(env_scale, denoiser_on, upscaling);
    return want ? got && std::strcmp(got, want) == 0 : got == nullptr;
  };
  EXPECT(scaleIs(nullptr, true, false, "0.75"));   // native, denoiser on
  EXPECT(scaleIs("", true, false, "0.75"));        // empty is unset
  EXPECT(scaleIs(nullptr, true, true, nullptr));   // upscaling: already reduced
  EXPECT(scaleIs(nullptr, false, false, nullptr)); // denoiser off
  EXPECT(scaleIs(nullptr, false, true, nullptr));
  EXPECT(scaleIs("0.5", true, false, nullptr));  // the player's own wins
  EXPECT(scaleIs("1", true, false, nullptr));

  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.denoisescale"];
  [d removePersistentDomainForName:@"launcher_options_test.denoisescale"];
  RegisterDefaults(d);
  auto applied = [&] {
    ApplyOptions(d);
    const char* e = std::getenv("RECOMP_RT_DENOISE_SCALE");
    return std::string(e ? e : "(unset)");
  };
  auto set = [&](NSInteger rt, NSInteger aa, NSInteger scale, NSInteger percent) {
    [d setInteger:rt forKey:kRayTracingKey];
    [d setInteger:aa forKey:kAntiAliasingKey];
    [d setInteger:scale forKey:kMetalFXScaleKey];
    [d setInteger:percent forKey:kMetalFXCustomScaleKey];
  };
  unsetenv("RECOMP_RT_DENOISE_SCALE");
  setenv("GTAIV_RT_DENOISE", "1", 1);
  set(1, 2, 0, 85);
  EXPECT(applied() == "0.75");  // native, asked for: the cheaper denoise
  // The real sequence in one process, with no manual unset of the scale
  // between plays: the filled 0.75 must not survive into the upscaling
  // launch, or the vendor would reduce the already-reduced input again.
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 2, 1, 85);
  EXPECT(applied() == "(unset)");  // upscaling (denoiser on by default): full price
  EXPECT(std::string(std::getenv("GTAIV_RT_DENOISE") ?: "") == "1");
  // A shell-set scale is not the launcher's fill: preserved across both.
  setenv("RECOMP_RT_DENOISE_SCALE", "0.5", 1);
  setenv("GTAIV_RT_DENOISE", "1", 1);
  set(1, 2, 0, 85);
  EXPECT(applied() == "0.5");  // native, asked for: the player's own wins
  set(1, 2, 1, 85);
  EXPECT(applied() == "0.5");  // upscaling: still the player's own
  unsetenv("RECOMP_RT_DENOISE_SCALE");
  unsetenv("GTAIV_RT_DENOISE");
  set(1, 2, 0, 85);
  EXPECT(applied() == "(unset)");  // native, denoiser off by default: nothing to scale
  setenv("GTAIV_RT_DENOISE", "0", 1);
  set(1, 2, 0, 85);
  EXPECT(applied() == "(unset)");  // an explicit 0 wins for the scale too
  setenv("GTAIV_RT_DENOISE", "1", 1);
  setenv("RECOMP_RT_DENOISE_SCALE", "0.5", 1);
  set(1, 3, 0, 100);
  EXPECT(applied() == "0.5");  // the player's own scale is never overwritten
  setenv("RECOMP_RT_DENOISE_SCALE", "", 1);
  EXPECT(applied() == "0.75");  // an empty shell value is unset: the default applies
  unsetenv("RECOMP_RT_DENOISE_SCALE");
  unsetenv("GTAIV_RT_DENOISE");
  [d removePersistentDomainForName:@"launcher_options_test.denoisescale"];
}

// The one move to storing only changes: what earlier versions stored on
// Play, the old defaults among it.
void TestClearedOnce() {
  NSDictionary* defaults = @{@"Episodes" : @NO, @"PhoneCheats" : @NO, @"PlayerFullDamage" : @NO,
                             @"EpisodeRadioOwn" : @YES, @"FixLadders" : @YES, @"AlwaysRun" : @NO};
  // Everything stored as the old version had it on Play: the episodes and
  // the phone cheats on (their old default), the player's own choices.
  NSDictionary* stored = @{@"Episodes" : @YES, @"PhoneCheats" : @YES, @"PlayerFullDamage" : @NO,
                           @"EpisodeRadioOwn" : @NO, @"FixLadders" : @YES, @"AlwaysRun" : @YES};
  NSArray* cleared = ClearedOnce(stored, defaults);
  EXPECT(Has(cleared, @"Episodes"));      // an old default: the new one
  EXPECT(Has(cleared, @"PhoneCheats"));   // the same
  EXPECT(Has(cleared, @"FixLadders"));    // equal to its default
  EXPECT(Has(cleared, @"PlayerFullDamage"));
  EXPECT(!Has(cleared, @"EpisodeRadioOwn"));  // turned off by the player: kept
  EXPECT(!Has(cleared, @"AlwaysRun"));        // turned on by the player: kept
  // Each key once, though both rules take it.
  NSUInteger n = 0;
  for (NSString* k in cleared) n += [k isEqualToString:@"PlayerFullDamage"];
  EXPECT(n == 1);
  // Nothing stored: nothing but the defaults themselves to clear.
  NSArray* none = ClearedOnce(defaults, defaults);
  for (NSString* k in none) EXPECT(defaults[k] != nil);
  EXPECT(!Has(ClearedOnce(@{}, defaults), @"Episodes"));
}

// The episodes' note for a game folder on disk: none for a folder without
// episodes or with complete ones; for an episode's folder with setup2.xml
// and no list, the folder and the file. Names are found without case.
void TestEpisodesNote() {
  NSFileManager* fm = NSFileManager.defaultManager;
  // A throwaway folder in the current directory (the build directory under ctest).
  NSString* game = [fm.currentDirectoryPath stringByAppendingPathComponent:@"launcher_options_test.game"];
  [fm removeItemAtPath:game error:nil];
  auto file = [&](NSString* rel) {
    NSString* path = [game stringByAppendingPathComponent:rel];
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    EXPECT([fm createFileAtPath:path contents:[NSData data] attributes:nil]);
  };
  auto says = [](NSString* note, NSString* what) { return note && [note rangeOfString:what].location != NSNotFound; };
  EXPECT(EpisodesNote(nil) == nil);
  EXPECT(EpisodesNote(@"") == nil);
  EXPECT(EpisodesNote(game) == nil);  // no such folder
  file(@"GTAIV.exe");
  EXPECT(EpisodesNote(game) == nil);  // no episodes
  file(@"TLAD/setup2.xml");
  NSString* note = EpisodesNote(game);
  EXPECT(says(note, @"TLAD") && says(note, @"E1_List.txt") && !says(note, @"E2_List.txt"));
  // A folder of that name is not the file.
  [fm createDirectoryAtPath:[game stringByAppendingPathComponent:@"TLAD/E1_List.txt"] withIntermediateDirectories:YES attributes:nil error:nil];
  EXPECT(EpisodesNote(game) != nil);
  [fm removeItemAtPath:[game stringByAppendingPathComponent:@"TLAD/E1_List.txt"] error:nil];
  file(@"TLAD/e1_list.TXT");  // without case
  EXPECT(EpisodesNote(game) == nil);
  file(@"tbogt/SETUP2.XML");  // without case
  note = EpisodesNote(game);
  EXPECT(says(note, @"TBoGT") && says(note, @"E2_List.txt") && !says(note, @"E1_List.txt"));
  file(@"tbogt/E2_List.txt");
  EXPECT(EpisodesNote(game) == nil);
  [fm removeItemAtPath:game error:nil];
}

void TestBloomOwnership() {
  NSUserDefaults* d = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.bloom"];
  RegisterDefaults(d);
  EXPECT(BloomSelection(d) == 1);
  [d setVolatileDomain:@{kBloomKey:@NO, kBloomInGameKey:@YES} forName:NSArgumentDomain];
  EXPECT(BloomSelection(d) == 2);
  ApplyOptions(d);
  ApplyBloomOwner(d);
  EXPECT(std::string(std::getenv("GTAIV_BLOOM") ?: "") == "0");
  EXPECT(std::string(std::getenv("GTAIV_BLOOM_OWNER") ?: "") == "menu");
  [d setVolatileDomain:@{kBloomKey:@NO, kBloomInGameKey:@NO} forName:NSArgumentDomain];
  EXPECT(BloomSelection(d) == 0);
  ApplyOptions(d);
  ApplyBloomOwner(d);
  EXPECT(std::getenv("GTAIV_BLOOM_OWNER") == nullptr);
  EXPECT(std::string(std::getenv("GTAIV_BLOOM") ?: "") == "0");
  [d removeVolatileDomainForName:NSArgumentDomain];
}

}  // namespace

int main() {
  @autoreleasepool {
    NSUserDefaults* hud = [[NSUserDefaults alloc] initWithSuiteName:@"launcher_options_test.hud"];
    [hud setVolatileDomain:@{kHudKey:@NO} forName:NSArgumentDomain];
    setenv("MTL_HUD_ENABLED", "1", 1);
    ApplyLauncherHud(hud);
    EXPECT(std::getenv("MTL_HUD_ENABLED") == nullptr);
    [hud setVolatileDomain:@{kHudKey:@YES} forName:NSArgumentDomain];
    ApplyLauncherHud(hud);
    EXPECT(std::getenv("MTL_HUD_ENABLED") && std::string(std::getenv("MTL_HUD_ENABLED")) == "1");
    [hud removeVolatileDomainForName:NSArgumentDomain];
    TestExtras();
    TestListsApart();
    TestDefaults();
    TestClearedOnce();
    TestSharpening();
    TestConsoleGamma();
    TestMetalFXScales();
    TestBloomOwnership();
    TestColourFilter();
    TestFrameLimit();
    TestFrameGen();
    TestNetworkPlay();
    TestEpisodesNote();
    TestTvDefaults();
    TestLauncherLanguage();
    TestRayTracing();
    TestDenoiserDefault();
    TestDenoiseScaleDefault();
  }
  if (g_failures) return 1;
  std::puts("launcher_options_test: ok");
  return 0;
}
