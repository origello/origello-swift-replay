# OrigelloReplay for Swift

Sends an iPhone app's crashes, frozen screens and errors to Origello, and, after the person says yes, recordings of the screen. It works beside [Origello's Swift package](https://github.com/origello/origello-swift), which counts the app's screens and events, and needs no setup of its own: it takes the key, the address and the consent that `Origello.start` was given. It works from iOS 15.

It is a package of its own because it brings Sentry's SDK, whose download is large: an app that adds only Origello's package downloads nothing else.

## Install

It needs Xcode 16 or later, and Origello's package at the same version. In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/origello/origello-swift-replay`, choose **Exact Version** with the version of your Origello package, and add the library `OrigelloReplay` to your app's target.

In a `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/origello/origello-swift", exact: "0.1.0-alpha.1"),
    .package(url: "https://github.com/origello/origello-swift-replay", exact: "0.1.0-alpha.1"),
],
```

and in your target's dependencies `.product(name: "OrigelloReplay", package: "origello-swift-replay")` beside `.product(name: "Origello", package: "origello-swift")`.

**Both packages have the same version,** and each `OrigelloReplay` takes exactly the Origello of its own version: Swift Package Manager stops with an error when the two differ. To update, change both versions together.

## Start

Start it after Origello, as the app starts:

```swift
import Origello
import OrigelloReplay

Origello.start(key: "dk_browser_...", host: "https://app.origello.com")
OrigelloReplay.start()        // crashes, frozen screens and errors, from now on
```

A crash is sent at the next start of the app. **Readable crashes** need the build's symbol files (dSYM): upload them with `npx origello symbols upload path/to/App.app.dSYM`, as a step of the build.

**An error that the app caught** goes with up to 10 fields of its own, as text:

```swift
do {
    try await pay(order)
} catch {
    OrigelloReplay.captureError(error, ["order_id": order.id])
}
```

Field names that begin with `_` or `origello.` are left out. Put what you need to know in fields, not in the error's text.

## Sentry's SDK

`OrigelloReplay` is built on [Sentry's SDK for Apple platforms](https://github.com/getsentry/sentry-cocoa) (MIT), unchanged, versions 9.38.x. Swift Package Manager fetches it with this package: Sentry's binary frameworks, about 900 MB, which Xcode keeps in its caches. Your app builds and links only the part that it uses. The app needs no Sentry account and never talks to Sentry's servers: what Sentry's SDK sends goes to your Origello address.

Sentry is a trademark of Functional Software, Inc. Origello isn't made or endorsed by Sentry.

Sentry's SDK is set up to send only what Origello uses: crashes, frozen screens, errors, sessions (for crash-free users), and recordings after `record()`. Tracing, profiling, logs, metrics, screenshots, the view tree, attachments and failed requests are off, the IP address isn't sent, and requests' addresses lose their query in the steps before a crash. Each crash and recording names Origello's session, the anonymous ID and, after `identify`, your user ID. An app that uses Sentry's SDK already can't use `OrigelloReplay` beside it: one app has one Sentry SDK.

## Before a yes

Nothing is sent while Origello doesn't count: with `consent: .ask` before the yes, after `Origello.consent(false)`, and with `cookieless: true`. A no also deletes the crashes and recordings that wait on the phone.

## Recordings

Apple's [App Review Guideline 2.5.14](https://developer.apple.com/app-store/review/guidelines/#software-requirements):

> Apps must request explicit user consent and provide a clear visual and/or audible indication when recording, logging, or otherwise making a record of user activity.

So nothing is recorded until `record()`, and the app calls it only after it has asked, never from the first screen by itself, and shows a sign while it records:

```swift
struct RecordingSettings: View {
    @State private var recording = OrigelloReplay.isRecording

    var body: some View {
        Toggle("Record my screen to help fix problems", isOn: Binding(
            get: { recording },
            set: { yes in
                if yes { OrigelloReplay.record() } else { OrigelloReplay.stopRecording() }
                recording = OrigelloReplay.isRecording
            }
        ))
    }
}
```

- **The yes is kept** until `stopRecording()` or Origello's no, so ask once: at the next launch `OrigelloReplay.start()` records again. A `record()` while Origello doesn't count is forgotten.
- **`OrigelloReplay.isRecording`** says whether it records now, for the sign: a small red dot, say, on the screens that are recorded.
- **What is recorded:** the 30 seconds before each error or crash, and whole visits as the project's replay settings say: visits that open a screen it names (`/checkout` or `checkout` names the screen `checkout`), visits in which the app tracks an event it names, and a few ordinary visits a day. Recordings count against the project's replays as those of a browser do.
- **Offline,** whole visits aren't recorded; the 30 seconds before an error wait on the phone and go with it.
- **When Origello wants no more,** because replay is off, the month's replays are used, or enough visits of that kind were recorded today, it tells the app to stop. The app then records nothing until the next session.
- **In Origello's debug mode** (the simulator, a debug build), crashes and errors show only in Origello's Event Debugger, and recordings aren't kept, as debug events aren't.
- **A recording** is a video of the screen, one picture a second, with the screens' names, taps and the steps of the app.

## What a recording hides

Only what the app marks, and passwords, which iOS leaves out itself. Web pages, PDFs and videos inside the app are always covered. So mark each view that shows or asks for something personal: emails, names, addresses, messages, card fields:

```swift
Text(user.email).origelloHide()
```

```swift
cardNumberField.origelloHide()      // UIKit
```

A box of the view's colour covers it on the phone, so what it shows never leaves it. A PIN pad of the app's own gives the PIN away by its touches: `.origelloHide(touches: true)` also stops recording touches while it is on the screen.

`OrigelloReplay.record(hide: .all)` hides all text and pictures instead.

## The App Store's privacy questions

Beside the answers for Origello's package, which its README lists, add Diagnostics: **Crash Data**, **Performance Data** (frozen screens) and **Other Diagnostic Data** (the steps before a crash), linked to the person, for app functionality. With `record()`, also add what the recordings show and don't hide, and Usage Data: **Product Interaction** (taps).

The package brings its [privacy manifest](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files), which Xcode adds to your app's privacy report beside Sentry's. Sentry's lists its data as not linked to the person; this one lists it as linked, since each crash and recording names Origello's IDs.

## License

MIT

## This repository

It is a copy of the SDK, made at each release. Report problems in its issues.
