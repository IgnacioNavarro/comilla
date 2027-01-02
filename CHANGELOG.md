# Changelog

## Unreleased

- Add names and technical terms in **Vocabulary**. Comilla favors them during free dictation and keeps your spelling. See the [guide](docs/guide.md#vocabulary) and the [test results](docs/evaluation.md#vocabulary).
- Match **Saved phrases** much more reliably. In a test with full silent sentences from ten speakers, correct matches rose from 58% to 97%. Wrong matches fell from 10% to under 1%. Comilla still skips many short phrases. See the [test results and limits](docs/evaluation.md#saved-phrases).
- Run FLARE, a newer lip reader, as a [custom English model](docs/models.md#flare). In our tests, the version that we trained makes fewer word errors than the standard model in every group. We have not published that file. See the [test results and limits](docs/evaluation.md#flare).
- Teach Comilla **Your face**. Read 46 short sentences from the screen, aloud or without voice. The default English model then learns how you move your lips, on your Mac. In our tests, most people got fewer wrong words. See the [guide](docs/guide.md#your-face) and the [test results and limits](docs/evaluation.md#your-face).
- Use less memory during long sessions.
- See when Comilla skips a phrase, so you can mouth it again. The setup guide now starts with saved phrases.

## [0.4.0](https://github.com/IgnacioNavarro/comilla/releases/tag/v0.4.0) · Build 6 · 2026-12-21

- Start or stop dictation from the menu bar. Insert pending words in the selected field. Open saved phrases, setup and settings from the same menu.
- Install English in one click. Check progress as Comilla downloads, verifies and prepares the model.
- Choose a compatible English SafeTensors file in **Settings… → Advanced**. Return to the default without a new download.
- Keep the English weights separate from the public installer. See the [model terms](docs/models.md).

**Upgrade from 0.3.0.** Save any pending words. Quit Comilla and drag the new copy to the same Applications folder. Comilla reuses your installed English model. If direct typing stops, [reconnect this copy](docs/guide.md#the-switch-is-on-but-typing-is-off).

## [0.3.0](https://github.com/IgnacioNavarro/comilla/releases/tag/v0.3.0) · Build 5 · 2026-12-19

- Renamed Silent Prompt to Comilla. Added the smiling quotation marks to the app and menu bar. Kept the bundle identifier so upgrades can reuse preferences.
- Added a first-run guide for the camera, direct typing and practice. Added recovery steps for stale Accessibility permissions.
- Added a local installer that verifies downloads, builds the app and backs up the old copy.
- Added an English-only disk image with a drag-to-Applications window and a one-time download. The native MLX helper prepares the verified files on the Mac.
- Signed the app and disk image with Developer ID. Both carry an Apple notarization ticket.
- Moved Spanish to a separate source beta. The default source build now uses English only.
- Added English and Spanish setup instructions, a test guide and source release checks.

**Upgrade note.** Quit the old app. Use the same Applications folder or run `Scripts/install.sh` for a source update. After the update, macOS may ask for permissions again. [Reconnect the current copy](docs/guide.md#the-switch-is-on-but-typing-is-off).

**Known limits.** Free dictation can produce incorrect words. Some editors do not support direct insertion. The Spanish beta host can limit downloads. See [recognition results](docs/evaluation.md) and [model terms](docs/models.md).
