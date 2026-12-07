# Cross-verification brief — why ezCORE is parked, not the first money focus

**Date:** 6 December 2026
**Status:** external audit memo, written for independent verification. Not legal, tax or investment advice.
**Decision under review:** for the next 90 days, **park ezCORE** and focus on ezCHAIN’s paid services/licensing path. Revisit ezCORE only on a named trigger (§8).
**Repo-policy note:** `AGENTS.md` says the public repo contains “the product only” and forbids working notes. This file is an external audit memo requested for cross-verification. If the rule is enforced, move it to `~/Projects/ezcore-workspace/docs/research/` and leave a one-line pointer here.
**How to use this file:** do not trust it. Re-run the commands in §9, open the cited files, and mark each claim **confirmed**, **stale**, or **false**.

---

## 1. The decision in one paragraph

ezCORE has the larger, friendlier audience, but it cannot take a real payment for roughly **4–6 months**. The Android APK installs and the Flutter shell renders, but it contains **no cores**; no game has ever played in-app on any target; iOS has no signed release path; the runtime answers **23 of 102** libretro environment commands; and the GPL-3.0/App Store plus ROM/BIOS posture is a red legal risk. Its consumer economics are cents per user. ezCHAIN, by contrast, has a working paper stack, a 1–2 week path to a releasable alpha, and a buyer who pays $500–$1,000/month. One ezCHAIN support client is worth 100–200 ezCORE supporters.

---

## 2. Verdict and scores

| Dimension | Score | Meaning |
|---|---:|---|
| Monetization readiness | **2 / 10** | Purchase plumbing exists; no store product, no signed build, no compliant recurring value |
| Overall ship readiness | **3 / 10** | Polished shell, real kernel progress, but no in-app play on any platform |
| Audience size | 9 / 10 | Tens of millions of emulator installs; retro handhelds ~18M units/year (estimate) |
| Willingness to pay | 2 / 10 | 0.1–1% conversion; $3–$5 one-time or donation |
| Legal risk | **RED** | GPL-3.0/App Store conflict; ROM/BIOS/DMCA; Nintendo enforcement precedent |

**Time to first paying customer:** **4–6 months** for an Android-first, tips-only launch, assuming signing, store accounts, a device and legal answers arrive on time.
**Time to the five-platform v1.0 the README promises:** **6–9 months**.
**Realistic month-3 revenue if launched well:** **$50–$200** (median); **$400–$1,200** in the top decile.
**Realistic $10k/month:** 2–4 years, 1M+ installs, and a real sync subscription — or a B2B/preinstall deal.

---

## 3. What is verified today

| Claim | Evidence | Re-check |
|---|---|---|
| Android debug APK installs and launches; onboarding, Add games and Systems render | Audit on 6 Dec 2026 installed the APK on an arm64-translated emulator; `MainActivity` fully drawn after ~18s | `adb install`, launch, open Systems |
| The Android build has **no cores**: Systems says “Installed 0 / Available 21” | v0.2.0 APK contains no core binaries; today’s debug APK contains only `libezcore_surface.so` | `unzip -l <apk> \| grep -E "\.so$\|cores"`; open Systems |
| No game has played in the app on any target | Launch plan: “Games playing in the app: not proven on any target”; `docs/MATRIX.md:27-44` records headless harness results only | Read `ezcore-workspace/docs/launch/README.md:20`; check MATRIX cells |
| Linux is the only platform with meaningful core evidence | 13 cores BOOTS or better; 7 RENDERS in the headless harness (`docs/MATRIX.md:27-43`) | Run the native harness; inspect MATRIX |
| macOS has one PLAYS cell (PocketBit) from a scripted harness, not the app | `docs/MATRIX.md:27`; commit `5b0a8bf` | Read MATRIX and the commit message |
| Windows has **zero** `windows-x64` pins/assets | `cores/release.json:26-29` | Read `release.json` |
| iOS has **zero** `ios-arm64` pins and no signed path | `docs/MATRIX.md:59`; `scripts/release.sh:140-156` deliberately fails | Run `scripts/release.sh`; read MATRIX |
| Tests: `flutter test` 1,227 passed, 34 skipped, 2 failed (environmental); `ctest` 31/31; `flutter analyze` clean | Audit run, 6 Dec 2026; failures are `runtime_smoke_test.dart` (no staged cores) and `toolchain_pin_test.dart` (untracked Gradle file) | `flutter test`, `ctest`, `flutter analyze lib/ test/` |
| Roadmap’s “441 passed, 15 skipped, CTest 3/3” is stale | `ROADMAP.md:66-68` vs today’s counts | Compare |
| Android release script builds an **APK**, not an AAB | `scripts/release.sh:138`; no `bundleRelease`/`appbundle` anywhere | `grep -rn "bundleRelease\|appbundle" android scripts` |
| Android signing falls back to the **debug key** when no keystore is set | `android/app/build.gradle.kts:81-109` | Read the Gradle file |
| Kernel answers **23 of 102** environment commands | `runtime/src/runtime.c:568-920`; `ROADMAP.md:89-90`; `docs/PLATFORM.md:78-95` | Run the two `grep`/`wc -l` commands in `ROADMAP.md` |
| Vulkan frames are not presented | `hw_readback` returns false for Vulkan (`runtime/src/runtime.c:938-940`); roadmap records missing `set_image`/external texture | Read the code and roadmap |
| Mobile play is not on the native run loop | Commit `5b0a8bf` restricts the runtime-owned thread to Linux/Windows; Android/iOS/macOS use the Dart `Timer` path | Read the commit message |
| Diamond/tips UI and purchase stream exist, but no store products | `lib/support/purchase_store.dart:9-28`; `plans_sheet.dart`; `tips_sheet.dart`; no `.storekit` or Play product JSON | `grep -rn "diamond\." lib`; look for store config |
| Entitlement is local and user-editable; no expiry/receipt validation | `lib/support/entitlement.dart:75-249`; `persistence_service.dart:79-108` | Read the entitlement code |
| Paywall legal links are dead on Android/iOS | `openSupportUrl` handles macOS/Windows/Linux only (`lib/support/open_url.dart:13-27`) | Read the file |
| macOS direct build shows a broken store instead of Sponsors | `isAvailable` true on macOS (`purchase_store.dart:104-105`), but no StoreKit IAP | Read the code |
| HLE repos are absent locally; licensing report says 20 projects, 0 games running | `ezcore-workspace/repos.json`; `docs/launch/LICENSING-REPORT.md:21-47` | `ls ~/Projects/ezcore-hle-*`; read the report |
| Public traction | 0 stars, 0 forks, 0 watchers; v0.2.0 downloads: 11 Android APK, 9 Linux tarball, 1–5 per core | `gh api repos/0xJ1nn/ezcore/releases` |

---

## 4. Claims that are stale, overstated or false

| Claim | Reality | Where |
|---|---|---|
| “v0.2.0” implies a usable release | Only Linux is meaningfully usable; Android is a shell; macOS/Windows/iOS are absent or unverified | `README.md:130-132`; release notes |
| “One app, every screen” / topics promise Dreamcast, GameCube, Saturn, PSP | Those cores are not shippable; several are holds or scaffolds | repo topics; `docs/launch/README.md:22` |
| Diamond is a subscription with recurring value | Public docs say “unlocks nothing”; the business plan says 60-day early access; no gating code exists | `README.md:167`; `docs/TERMS.md:20-31`; `BUSINESS-AND-RELEASE-PLAN.md:3,60-77` |
| 7-day yearly trial | `trialEligible` is hard-coded false (`purchase_store.dart:213-216`) | Read the code |
| The “Core Module Exception” fixes App Store licensing | It fixes proprietary-core linking at most; it does not cure Apple’s GPL-incompatible usage rules or GPLv3 §6 Installation Information | `docs/LICENSING.md`; FSF/VLC precedent |
| HLE is a near-term differentiator | 20 private repos, 4 with code, 16 empty scaffolds, **0 games running**; proprietary HLE cannot link into GPL cores | `LICENSING-REPORT.md:21-47` |
| iOS is “being prepared” | There is no signed archive/IPA path; the release script exits 1 by design | `scripts/release.sh:140-156` |

The audit did **not** have a Mac, Windows host, iPhone or staged emulator cores. Apple/Windows/real-device claims are therefore unverified, not disproven.

---

## 5. Money math

| Model | At 10k installs | At 100k installs | Notes |
|---|---:|---:|---|
| No-value Diamond subscription | $5–$25/month | $50–$250/month | Store-policy and refund risk; do not ship |
| Tip jar | $34–$170 one-time | $340–$1,700 one-time | Honest, low friction, low revenue |
| $4.99 one-time Supporter | $212–$848 one-time | $2,120–$8,480 one-time | Best near-term consumer model |
| $2.99 paid app | ~$25k one-time | ~$254k one-time | Kills install volume; not recommended |
| $2.99/month sync (real service) | — | $1,270–$5,080/month at 0.5–2% | Only after save sync actually ships |

Anchors:

- Delta: **$20k+/month** on ~20M downloads (~$0.012 per download per year).
- RetroArch: **$760/month** from 304 paid Patreon members, as the category leader.
- PPSSPP Gold: **~$10k/month** after 13 years and 890k paid installs.
- The local business plan’s “100k installs × 2% × $20 × 0.85 = $34k/year” uses a real-subscription benchmark; the support-subscription rate is 20–120× lower. Treat it as a best case, not a plan.

**$1k** = ~200 supporters at $5, needing 12k–40k installs at 0.5–1.7% conversion.
**$10k/month** = ~2,000 paid sales/month at $4.99, or 1M+ installs with a real sync subscription, or B2B/preinstall deals.

---

## 6. Why the legal posture is RED

1. **ROM/BIOS/keys and DMCA §1201.** *Sony v. Connectix* and *Sony v. Bleem* protect clean-room emulation; they do not protect bundling BIOS/firmware/keys or facilitating ROM acquisition. Nintendo’s 2024 action against Yuzu settled for **$2.4M** plus a permanent injunction and destruction of keys; Ryujinx shut down after a Nintendo letter. Current-gen consoles and “external adapters” are the danger zone.
2. **GPL-3.0 vs App Store.** Apple’s usage rules are “further restrictions” the GPL forbids; VLC was pulled in 2011 and returned only after relicensing. The “Core Module Exception” is a linking exception, not a cure for §6/§10 on iOS. A CLA/dual licence or an MPL/permissive iOS build is the realistic path; otherwise keep the GPL build off iOS.
3. **Store policy.** Apple 4.7 permits emulators but 3.1.2 requires ongoing subscription value; Google Play forbids apps that install other apps, so a core downloader is out (bundle cores or use Play Feature Delivery); Microsoft Store bans emulators outright; Steam is a free funnel, not a revenue channel.
4. **Consumer law.** A subscription that “unlocks nothing” is vulnerable to Apple’s “rip-off” language, Google’s recurring-value rule, ROSCA/state auto-renewal laws, and EU/UK unfair-practices rules. Make it a one-time tip or a supporter tier with real benefits.

**Mitigation that would lower this to AMBER:** Android/GitHub only for now; no iOS until CLA/relicensing; no BIOS/ROMs/keys; no current-gen consoles; no HLE distribution; supporter purchase instead of a no-value subscription; a public compatibility matrix that matches what actually plays.

---

## 7. What to do instead (90 days)

**Do not spend the next 90 days on ezCORE.** The paid launch is 4–6 months away even with aggressive scope cutting.

Optional **2-week spike**, only if you want a creative break:

1. Build one Android debug APK with **three bundled cores** (NES, GB/GBC, GBA).
2. Prove a real game plays in-app on a real arm64 phone; record 60 seconds of gameplay.
3. Post it to r/SBCGaming and r/RetroHandhelds with an honest “pre-alpha, three systems” title.
4. If it clears ~1,000 installs and 50 Discord members, keep it as a side project. If not, stop.

**Revisit ezCORE when one of these is true:**

- ezCHAIN reaches ~$3k MRR and can fund a part-time emulator effort.
- A handheld maker offers a preinstall/licensing deal (the only fast B2B money).
- You have a Mac/Xcode lane and a GPL/iOS licensing answer.
- You have a playable Android build with 5+ systems and a creator willing to cover it.

---

## 8. What would change this verdict

| Signal | Effect |
|---|---|
| A playable Android build with 5 systems and a real gameplay video | Raises the P50 sharply; ezCORE becomes a viable side business |
| A mid-tier retro creator (50k–150k views) agrees to cover it | 500–1,500 installs and a credibility transfer; revisit |
| A handheld maker offers a preinstall deal | Flip to ezCORE for the B2B money |
| iOS GPL/relicensing is resolved and a Mac lane exists | iOS becomes a second funnel, not a blocker |
| The no-value Diamond is replaced by a $4.99 supporter purchase | Removes the store-rejection risk; still low revenue |
| You will not do outbound sales for ezCHAIN | ezCORE is the only self-serve fallback, but expect $100–$500/month after 6–12 months |

---

## 9. Claude / reviewer checklist

```bash
cd ~/Projects/ezcore
git status --short
git log -1 --oneline
flutter analyze lib/ test/
flutter test
cd runtime/build-linux && ctest --output-on-failure
unzip -l build/app/outputs/flutter-apk/app-debug.apk 2>/dev/null | grep -E "\.so$|cores" || true
adb install -r build/app/outputs/flutter-apk/app-debug.apk
# launch, open Systems, confirm "Installed 0 / Available 21"
grep -n "RETRO_ENVIRONMENT_" runtime/src/runtime.c | wc -l
grep -oE '^#\s*define\s+RETRO_ENVIRONMENT_[A-Z0-9_]+' runtime/external/libretro-common/include/libretro.h | awk '{print $2}' | sort -u | wc -l
sed -n '140,160p' scripts/release.sh
gh api repos/0xJ1nn/ezcore/releases --jq '.[] | {tag: .tag_name, assets: [.assets[] | {name, downloads: .download_count}]}'
gh api repos/0xJ1nn/ezcore --jq '{stars:.stargazers_count,issues:.open_issues_count}'
```

Answer these questions:

1. Does any core appear in the installed APK? Does a game actually boot in the app?
2. Is there a signed AAB or IPA anywhere, or only an APK with a debug fallback?
3. Does `scripts/release.sh` produce a store artifact, or exit 1?
4. How many environment commands does the kernel answer? Which missing ones block multi-disc or GPU cores?
5. Can a user complete a purchase today? Are store products, receipt validation, expiry and legal links present?
6. Does the iOS build bundle GPL cores without permission letters?
7. Do the repo description and topics promise systems that cannot ship?
8. What is the actual download count for the latest release?

If the app cannot play a game in-app, the monetization verdict stands regardless of the shell’s polish.

---

## 10. Sources

**Local reports (full detail):**

- `/tmp/opencode/research/ezcore-market.md` — market, case studies, unit economics, store reality
- `/tmp/opencode/research/ezcore-code.md` — code audit, store readiness, runtime gaps, effort
- `/tmp/opencode/research/distribution.md` — channels, audience, 30/60/90 curves
- `/tmp/opencode/research/legal-risk.md` — GPL/App Store, emulator law, DMCA

**Primary sources cited:**

- GitHub API: <https://api.github.com/repos/0xJ1nn/ezcore>
- Repo: <https://github.com/0xJ1nn/ezcore>
- Apple App Review Guidelines: <https://developer.apple.com/app-store/review/guidelines/>
- Google Play Developer Program Policy: <https://support.google.com/googleplay/android-developer/answer/18265346>
- Microsoft Store policies 10.13.10: <https://learn.microsoft.com/en-us/windows/apps/publish/store-policies>
- FSF on GPL and the App Store: <https://www.fsf.org/blogs/licensing/more-about-the-app-store-gpl-enforcement>
- VLC enforcement: <https://www.fsf.org/blogs/licensing/vlc-enforcement>
- Yuzu final judgment: <https://storage.courtlistener.com/recap/gov.uscourts.rid.56980/gov.uscourts.rid.56980.10.1.pdf>
- Ryujinx shutdown: <https://arstechnica.com/gaming/2024/10/switch-emulator-ryujinx-shuts-down-development-after-contact-by-nintendo/>
- Delta Patreon: <https://www.patreon.com/rileyshane/posts/delta-2-0-now-173021000>
- RetroArch Patreon: <https://www.patreon.com/libretro/about>
- PPSSPP Gold: <https://www.appbrain.com/app/org.ppsspp.ppssppgold>

---

## 11. Cross-project comparison (for the reviewer)

| Dimension | ezCORE | ezCHAIN |
|---|---|---|
| Time to first paying customer | 4–6 months | 2–8 weeks if you have a buyer |
| Revenue per customer | $5 one-time | $500–$1,000/month |
| Monetization readiness | 2/10 | 3/10 |
| Legal | RED | AMBER while paper-only |
| Distribution | Permissionless, needs creators | Trust-gated, needs outbound sales |
| Best model | $4.99 supporter; sync later | Deployment + support + AGPL licence |
| Verdict | Park; optional 2-week spike | **Focus first** |

The full ezCHAIN brief is at `~/Projects/ezchain/docs/CROSS-VERIFICATION-2026-12-06.md`. A reviewer should read both and check that the comparison is symmetric: the same evidence standard applied to one project must be applied to the other.
