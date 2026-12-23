# −34° — Native iOS Port (Swift + Metal)

Experimental native iOS port of [imperatoranton/severny-les](https://github.com/imperatoranton/severny-les) written in Swift, SwiftUI, and Metal.

All original game design, assets, shaders, audio, UI, and rights belong to **imperatoranton** (`@mamon.xx`). See the root [LICENSE](../LICENSE) and [THIRD_PARTY.md](../THIRD_PARTY.md) — this fork is strictly for personal experimentation and sharing proposed improvements with the original author.

## Building with Xcode

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
2. Generate the Xcode project:
   ```bash
   cd ios
   xcodegen generate
   ```
3. Open `Minus34.xcodeproj` in Xcode, pick your signing team & bundle identifier, and build for an iOS 16+ device.
