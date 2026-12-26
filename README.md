# M8 Write

A free, native Mac app that fixes, rewrites and translates the text you select, in any app. The interface is built with Liquid Glass. No account, license, trial or telemetry.

Say it "mate write".

![M8 Write](site/public/img/share.png)

[Download](https://write.moiseencov.com) for macOS 26 or later on Apple silicon. The app has no Apple Developer ID yet, so macOS stops it the first time: open it once, then go to System Settings → Privacy & Security and click Open Anyway.

![Command list](docs/palette.png)
![Result with highlighted changes](docs/result.png)

## Use it

1. Select text anywhere.
2. Tap `⌃` Control twice, or press a shortcut:
   - `⌃⌃` or `⌃⌥F` fixes the text and replaces it at once: spelling and grammar, and also words that do not mean what you wanted to say and phrases a native speaker would not use. What is already natural stays as it is.
   - `⌃⌃` with the second tap held, or `⌃⌥R`, opens the command list. Pick a command, or type what you want, such as "make it warmer".
3. In the result, `↩` replaces the text, `⌘C` copies it, `⌘R` tries again, `⌘D` shows or hides the changes, and `⌘[` and `⌘]` move between versions. You can also type another request there. `⌘K` runs the same request with a second model and shows both answers side by side: `←` and `→` choose one, `↩` replaces the text.

![Two models side by side](docs/compare.png)

While a text is fixed on the spot, a small capsule above it shows the progress. In apps that do not tell where their text is, it appears at the bottom of the screen. Esc stops the work.

With nothing selected, `⌃⌃` selects everything in the field you are typing in, and a second `⌃⌃` fixes it. Fields with more than 20,000 characters and terminals are left alone. The command list then writes new text at the cursor.

### Replies that fit the conversation

Open the command list with nothing selected:

- "Suggest replies" reads the window in front and asks the model for three replies to choose from.
- To say it in your own words, turn on the eye button (`⌘E`) and type, for example, "say I'm sorry and offer help". The eye stays as you leave it.

Nothing is sent to anybody: a reply goes into the field at your cursor only after `↩` or a click on Insert. M8 Write reads the window only when you run such a request. It leaves out password fields, refuses the usual password managers, and keeps neither the window text nor the answers in the history. A password that is shown in plain letters looks like any other text, so hide it first. The text of the window goes to the model you chose, so with a cloud model it leaves your Mac. The list says so before you start, and `⌘K` never sends it to a service that has not had it yet. To keep it on your Mac, choose an on-device model.

Most apps hand over their text through Accessibility. For those that do not, M8 Write asks for Screen Recording, takes one picture of that window and turns it into text on your Mac. The picture itself is not saved or sent, and there is none when M8 Write sees a password field in the window.

The double tap can use another key or be off: Settings → General. For it, M8 Write asks macOS only for modifier keys and not for what you type.

With Claude Code, M8 Write keeps one copy of the tool started after a fix, so the next one comes about a third of a second sooner. It takes about 50 MB of memory, knows only your instructions, answers one text and then makes way for a new one. After four hours without a fix, none is kept.

You can change every command, shortcut and instruction in Settings. "Grammar Only" leaves your wording alone.

## Engines

Pick one in Settings → Engines. Each has its own menu of models.

![Engines](docs/engines.png)

| Engine | What you need | Where the text goes |
|---|---|---|
| Claude Code | The `claude` tool, signed in | Anthropic |
| Codex | The `codex` tool, signed in | OpenAI |
| Gemini | Antigravity CLI (`agy`), signed in, a free account is enough | Google |
| Grok | The `grok` tool, signed in | xAI |
| On-device model (Gemma 4 E4B, Gemma 4 E2B or Qwen 3.5 4B) | A 3–5 GB download, free. Remove it whenever you like | Stays on the Mac |
| Apple Intelligence | Turned on in macOS, free, only some languages | Stays on the Mac |
| Ollama, LM Studio, Jan and similar apps | The app running with a model. M8 Write finds it | Stays on the Mac, unless you pick one of their cloud models |
| OpenAI, Anthropic, Google Gemini, xAI, Mistral, DeepSeek, Groq, OpenRouter, or any server with the OpenAI format | An API key, paid by use | That provider |

The tools use the limits of the account they are signed in to, and M8 Write asks them for their current models, so a paid plan brings its models with it. "Recommended" is a quick model that suits editing, and it moves to newer versions by itself. The same menu sets how long a model thinks: Low, Medium or High, where the model has that setting. Low is the default, because more thinking made short texts slower and not better. Codex also has a Fast mode, which takes at least twice as much of the plan's limit. M8 Write keeps one `codex app-server` open for five minutes after the last use, so that answers start sooner. It uses Codex only in its isolated mode, without your `AGENTS.md`, tools or `notify` program, and not at all if your Codex settings send requests to another address or log them. The tools get no access to files, commands or the web, and M8 Write removes the conversation that `agy` and `grok` save after each request. When a request to `agy` is stopped before its first answer, that conversation can stay in its history. API keys are kept in the Keychain.

The on-device models with "Grammar Only" on 132 test sentences in 13 languages, on a MacBook Pro with M3 Pro:

| Model | Mistakes fixed | Correct text left alone | Typical time |
|---|---|---|---|
| Gemma 4 E4B, recommended with 16 GB of memory or more | 86 of 96 | 28 of 36 | 1.3 s |
| Qwen 3.5 4B | 77 of 96 | 31 of 36 | 1.1 s |
| Gemma 4 E2B, for Macs with 8 GB | 72 of 96 | 28 of 36 | 0.9 s |

An answer counts only when it matches the expected sentence exactly, so some valid corrections count as misses. Most sentences come from [llm-grammar-bench](https://github.com/mebokihq/llm-grammar-bench).

## Build

You need an Apple silicon Mac with macOS 26 or later, and Xcode. Built and tested on macOS 27.3 with Xcode 27.3.

```sh
xcodebuild -downloadComponent MetalToolchain   # once
scripts/build.sh --install                     # builds and copies M8 Write to /Applications
```

At first launch, allow Accessibility access. macOS ties that permission to the code signature. Without a signing certificate in your keychain, you have to allow it again after every build.

## Develop

```sh
swift test --package-path Core                 # tests for the logic
scripts/build.sh --debug                       # builds "M8 Write Debug" with its own settings
M8WRITE_SHOWCASE=/tmp/shots M8WRITE_ON_SCREEN=1 "build/M8 Write Debug.app/Contents/MacOS/M8Write"
                                               # plays the interface over the whole screen for a minute and saves pictures of it
M8WRITE_SHOWCASE=/tmp/shots M8WRITE_ENGINES=claude,local "build/M8 Write Debug.app/Contents/MacOS/M8Write"
                                               # sends sample texts through real engines
M8WRITE_SHOWCASE=/tmp/shots M8WRITE_SERVER=http://localhost:9917/v1 "build/M8 Write Debug.app/Contents/MacOS/M8Write"
                                               # tries every API format on a stand-in server
swift scripts/make-icon.swift design/logos/lens.png   # rebuilds the app icon
```

- `Core` holds commands, prompts, the word diff and the stream parsers.
- `Sources/M8Write/Engines` holds one file per kind of engine.
- `Sources/M8Write/System` holds shortcuts, reading and replacing the selection, and the floating windows.
- `Sources/M8Write/UI` holds the interface.

## Updates

M8 Write looks for a new version every 6 hours, downloads it and installs it while the Mac is idle. You can turn that off in Settings → General. Updates are signed, and M8 Write refuses one with a wrong signature.

To publish a version:

```sh
npx wrangler login                             # once
scripts/publish.sh 1.2 "What is new"           # add --dry-run to stop before publishing
```

- The site is https://write.moiseencov.com, a Cloudflare project named `m8-write` with files only. Cloudflare does not bill requests for files, so it costs nothing at any number of downloads. Files can be up to 25 MiB.
- The script keeps every published version in `releases/`, which is not in Git, and uses the last two to make small updates that contain only the difference.
- The signing key is in the login keychain of the Mac that publishes, under "dev.m8write.app". Without that key, installed copies accept no more updates, so keep a backup of it. To publish from another Mac, move the key and `releases/`.
- With a Developer ID certificate, the script also notarizes the app. Without one, macOS blocks the first launch on other people's Macs, and the script stops unless you add `--unnotarized`.

## Safety

- Before pasting, M8 Write checks that the same text is still selected in the same place. If not, it changes nothing and offers the result for copying.
- An answer that broke off or was cut short is never pasted.
- Your clipboard is put back after every paste. macOS may ask once whether M8 Write may read it.
- M8 Write refuses password fields that macOS or the app marks as such, the usual password managers, and whatever an app marks as a secret when it copies it.
- It never replaces text in the usual terminals, because a pasted line can run there. The result is offered for copying.
- A server on another computer can be used over plain `http://` when it needs no key. Others on that network can then read the text, so do that only in a network you trust.

## Ideas and bugs

Ideas and bugs: [open an issue](https://github.com/stackoverworld/m8-write/issues/new/choose). Pull requests are by invitation.

Found a security problem? Please report it privately: Security → Report a vulnerability on GitHub.

## Limits

- Bold, italics, underlining and links stay on the words they belong to when an app copies them as formatted text and accepts them back. A text that changes a lot, such as a translation, is pasted as plain text, unless the whole selection looks the same. So is a selection with a list or a table.
- Code editors may copy the whole line when nothing is selected. So after a double tap, M8 Write opens the command list instead of fixing at once when an app does not tell what is selected and the copy ends with a line break.
- In apps that do not tell macOS where the cursor is, text written from scratch is offered for copying instead of being inserted.

## Credits

M8 Write is under the [MIT license](LICENSE). The licenses of everything it is built with are in the app: Settings → General → Licenses.

The logos in `Resources/Logos` come from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT). They are trademarks of their owners and only show whose model is in use. Updates use [Sparkle](https://sparkle-project.org). The site is set in [Geologica](https://github.com/monokromskriftforlag/geologisk) (OFL).
