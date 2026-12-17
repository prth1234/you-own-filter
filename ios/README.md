# **Native iOS client**

The SwiftUI client uses the web app's API. It saves its session in Keychain. The archive URL and owner account are supplied at sign-in.

## **Run the simulator test**

From the repository root, build the web app and start it with a disposable fixture.

```sh
npm ci
npm run build
fixture_dir=$(node ios/test-fixture.mjs)
STORAGE_MODE=local HOUSE_NOTES_LOCAL_DIR="$fixture_dir" \
  LOCAL_PASSWORD=ArchiveSimulatorFixture SESSION_SECRET="$(openssl rand -hex 32)" \
  npm run start -- --hostname 127.0.0.1 --port 3414
```

Boot a simulator in Xcode. Run `xcrun simctl addmedia booted public/icon-192.png` from the repository root so the photo picker has an image to select. Run `ArchiveFlowTests` with the `YourOwnFilter` scheme on that simulator. Use a fresh fixture for each run.

The test checks sign-in, photo picking, clipboard image and text paste, sending, search, timeline jumps, and a saved session after relaunch.

## **Regenerate the Xcode project**

The generated project is checked in. If you change `project.yml` or add a source file, run `xcodegen generate --spec ios/project.yml` from the repository root.
