# Storyline

A native screenwriting app for the Mac, written in Swift.

## What it does

- Lays out scripts on real pages as you type, with standard margins, `(MORE)` and `(CONT'D)`.
- Moves between elements with Return and Tab. After a speech, Return goes to whoever answers; type a sentence instead and the line becomes action. Suggests who speaks next, places and times by reading the scene you're in. It offers people the action has introduced, and never replaces a finished name.
- Shows scenes in a sidebar and as index cards. Drag to reorder them, double-click a card to open its scene.
- Saves [Fountain](https://fountain.io) files, which are plain text that other screenwriting apps can open.
- Imports PDFs and Final Draft `.fdx` files as new, editable scripts, leaving the original alone: File > Import, or drop the file on a window.
  Scenes, names, dialogue, scene numbers and the title page are worked out from where the words sit on the page. Scanned PDFs are read with
  on-device text recognition.
- Exports PDF and `.fdx`.
- Title page, script report, scene numbers, dual dialogue, notes, US Letter and A4, dark mode.

- Prompts on every line: a label and hint for what goes there, likely speakers, places and times, and a "what next" menu when you press Return on an empty line.
- Takes rough writing: `sam (quietly): hey` becomes a cue, a parenthetical and a speech as you type, and pasted notes are sorted into scenes, action and dialogue. Undo keeps a line as typed.
- Jot Down an Idea (⌘J) files a thought as a note under the current line without moving the caret. Notes are listed in the sidebar and never print.
- Focus on Writing (⇧⌘F) hides the panels, fades everything but the current line or speech, and holds it at a steady height.
- Format check (⇧⌘K): 39 checks on headings, character names, dialogue, parentheticals, transitions, action and spacing. Each says why it matters. Mistakes are kept apart from suggestions, most have a one-click fix, and you can ignore a line or turn a check off.
- Share: make a private link for each person. They open the script whenever they like, on a Mac or in the [web app](https://storyline-app.pages.dev), even when you're away. Turn off any link, or stop sharing and the script leaves the server. No accounts. What you write offline is kept and sent later. The key is never written into the script file.
- Write live with an invite code: edit one script at the same time, with each other's cursors, your own undo, and writing that carries on through a dropped connection. It connects directly on the same network, and through a small relay elsewhere. The relay passes on messages it can't read and stores nothing.

## Build

Needs macOS 14 or later and Xcode.

```bash
scripts/build-app.sh
```

This makes `dist/Storyline.app`. Drag it to Applications to install it. Add `--universal` to support Intel Macs.
The app is signed for local use only. To share it with others, sign it with a Developer ID (`SIGN_IDENTITY`) and notarize it.

For TestFlight, run `scripts/testflight.sh` to make a sandboxed, universal archive, or add `--upload` to sign it and send it to App Store Connect. That needs Xcode signed in to a paid developer team and an app record there. Set `TEAM_ID` if you belong to more than one team.

```bash
scripts/test.sh
```

### Shared projects

They are kept by the web app's server, whose address is `StorylineSite` in `Resources/Info.plist`. `SharedProjectTests` need one to talk to: set `STORYLINE_SITE` when running `scripts/test.sh`, or most of them are skipped.

### Relay

`relay/` is a Cloudflare Worker that connects writers who aren't on the same network. To run your own: `cd relay && npm install && npx wrangler login && npx wrangler deploy`, then put its address in `ColdOpenRelay` in `Resources/Info.plist`. Without an address, sharing works on the local network only.

## Layout

- `Sources/ScriptCore`: script model, Fountain and FDX, pagination, PDF. No interface code.
- `Sources/ColdOpen`: the app.

## Not there yet

- With an invite code, the person sharing has to have the script open for others to join. Private links don't need that.
- Private links open from File > Join a Script, not by clicking them, which opens the web app.
- Renaming a script file doesn't rename the shared project.
- Revision mode (colored pages, revision marks) and locked pages.
- Script notes, revision marks, tags and beats from `.fdx` files are not imported. The app says so when it opens one.
- PDF import can mistake a paragraph's type in unusual layouts, and doesn't keep underlining or lyrics.
- FDX export leaves out sections and notes.
- Dual dialogue is side by side in PDF, one after the other in the editor.
- iPad and iPhone.
