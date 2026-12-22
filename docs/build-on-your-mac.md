# Build Developer OS 2.6.0 on your own Mac

You can make the unsigned IPA on your Mac with one command. You do not need GitHub or a cloud build.

## What you need on the Mac

- Xcode 27.2 with the iOS SDK. Open Xcode one time and let it finish its first setup.
- Homebrew.
- Rust (rustup). If it is missing, the script says so in plain words.
- An internet connection for the first run. It downloads Husk, llama.cpp, and other sources.

The script installs `xcodegen`, `meson`, `ninja`, and `pkg-config` with Homebrew when they are missing. It adds the Rust target for iPhone when it is missing. It never installs Homebrew itself.

## The one command

Open Terminal. Paste this line and press Return:

```sh
git clone https://github.com/s727276/DeveloperOS.git ~/DeveloperOS && bash ~/DeveloperOS/tools/build_local.sh
```

That is all. Once Xcode and Homebrew are on the Mac, you do not need to do anything else.

## What happens

- The script prints one short line before each step. VoiceOver reads these lines in Terminal, so you hear where the build is.
- All work stays in `~/DeveloperOS-build`. Your project folder is not changed.
- The first run takes a long time, maybe an hour. It builds the helper libraries and llama.cpp from source.
- Later runs are fast. They reuse the built helper libraries and llama.cpp in `~/DeveloperOS-build`.
- The build is unsigned. No Apple ID, password, or key is needed or printed.

## What you hear at the end

When it works, the last line says:

```
IPA ready: /Users/<your-name>/Desktop/DeveloperOS-2.6.0-unsigned.ipa
```

The file `DeveloperOS-2.6.0-unsigned.ipa` is on your Desktop. Install it with your sideloader as before.

When it fails, the script says `Build failed.`, prints the last error lines, and shows the path to the full log.

## Optional: build from the Xcode app with VoiceOver

The IPA command above is the easier route. Use this Xcode route only if you want to build and run the app from Xcode yourself.

Paste this line in Terminal and press Return:

```sh
git clone https://github.com/s727276/DeveloperOS.git ~/DeveloperOS && bash ~/DeveloperOS/tools/build_local.sh --xcode-only
```

If you already have `~/DeveloperOS`, paste only this part:

```sh
bash ~/DeveloperOS/tools/build_local.sh --xcode-only
```

What this mode does:

- It does every step up to the engine, then makes the Xcode project. It does not make an IPA and it does not use `xcodebuild`.
- At the end you hear `The rest is done in Xcode` and `Xcode project ready:` with the path to `ios/DeveloperOS.xcodeproj` inside `~/DeveloperOS-build/Henge`.
- Then Xcode opens by itself with the project.

Then, with the Xcode window focused:

1. Choose the `DeveloperOS` scheme: open the Product menu, choose Scheme, then `DeveloperOS`.
2. In the Project navigator (Command+1), select the `DeveloperOS` project, then the `DeveloperOS` target under Targets. Open the Signing and Capabilities tab.
3. Turn on Automatically manage signing.
4. In the Team menu, choose your free Apple ID team.
5. Connect your iPhone by cable, unlock it, and trust the Mac if it asks.
6. Open the Product menu, choose Destination, then your iPhone.
7. Press Command+R, or open the Product menu and choose Run.

The first Xcode build takes a few more minutes. Xcode builds a few extra helper files by itself before it builds the app. When it finishes, the app starts on the iPhone.

If Xcode says the bundle identifier `com.andrew.developeros` is not available, change it to another name that starts with `com.andrew.` in the Signing and Capabilities tab, and choose your team again.

If Xcode asks to turn on Developer Mode on the iPhone, allow it and restart the phone when it asks.

The app that Xcode installs is signed with your Apple ID and stops working after 7 days, as with any free Apple ID app. Install it again from Xcode to use it longer.
