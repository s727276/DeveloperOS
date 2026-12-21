# Build Developer OS 2.5.0 on your own Mac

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
IPA ready: /Users/<your-name>/Desktop/DeveloperOS-2.5.0-unsigned.ipa
```

The file `DeveloperOS-2.5.0-unsigned.ipa` is on your Desktop. Install it with your sideloader as before.

When it fails, the script says `Build failed.`, prints the last error lines, and shows the path to the full log.
