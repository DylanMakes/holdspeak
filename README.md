# HoldSpeak

A small macOS menu-bar dictation app. Hold a chosen keyboard key, speak, and release to insert the transcript into the focused text field.

## Install

1. Extract the macOS ZIP and move **HoldSpeak.app** to Applications.
2. Open it and choose **Enable permissions** in the settings window.
3. Allow Microphone, Speech Recognition and Accessibility in macOS settings. Return to HoldSpeak. Permission status is checked automatically. If the keyboard listener is unavailable, quit and reopen the app from Applications.
4. Choose a language and click the hold-key button to assign a key. The default is **Right Option**.
5. Focus a text field in another app, hold the key, speak and release.

A menu-bar waveform opens settings and Quit. A modifier or function key is usually the most practical choice. Assigning a normal letter consumes that key while dictation is active. Some system keys are reserved by macOS and may not be available.

## Troubleshooting

The settings window now shows Microphone, Speech and Accessibility separately. If a permission remains missing after enabling it, quit HoldSpeak completely and reopen the copy in Applications. In System Settings → Privacy & Security, make sure the permission entry refers to that copy. macOS may ask you to grant permissions again after replacing an ad hoc signed build.

If all three are granted but the listener is unavailable, check Input Monitoring in Privacy & Security and restart HoldSpeak. If the language lacks on-device recognition, choose another language in HoldSpeak settings.

## Privacy and limitations

HoldSpeak requests on-device recognition only. If the selected language or Mac does not support it, dictation stops with a message. Audio is not saved by the app. macOS Accessibility permission is needed to observe the selected key and paste text. Secure text fields are excluded when macOS exposes their accessibility role.

If focus changes before insertion, HoldSpeak copies the transcript to the clipboard when the new field is not secure. Normal insertion temporarily uses the clipboard and restores its previous contents when possible. Apps that reject synthetic paste may require manual insertion. Key selection is for standard keyboard keys.

The included universal app is ad hoc signed for testing. Public distribution should use a Developer ID signature and Apple notarization. Live microphone, permission and cross-app insertion testing is still needed on a Mac with those permissions granted.

## Build

Requires macOS 12 or later and Xcode Command Line Tools.

```sh
./scripts/build-macos.sh
./Tests/verify-build.sh build/HoldSpeak.app
```

The build produces a universal Apple silicon and Intel app in `build/HoldSpeak.app`. No external dependencies are required.
