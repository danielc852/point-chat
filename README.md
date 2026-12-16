# Point & Chat for Orca

A small menu bar app for a Mac that runs Orca. Press **Control+Shift+Space**, point at something
on the screen, type a question, and a bot of the Orca on this Mac answers in a small window.

It talks to Orca directly through Orca's local socket, so there is no sign-in and no server in
between. The bots are those of the Orca on this Mac, or those of the Orca on another Mac, reached
with `ssh`: see "Bots of another Mac".

**Unofficial.** A personal project, not made by or connected with the makers of Orca. Nothing is
set up in advance: the app has no address, bot or account built in. Each time the bar opens it
looks for an Orca running on the Mac it is on, and says so when there is none. An Orca update can
change the socket this app uses and break it.

## Using it

1. Press Control+Shift+Space (or the menu bar icon > Point and Chat). A rounded bar appears at
   the bottom of the window the pointer is in, and moves along when the pointer goes to another
   window or screen (until you drag the bar yourself). A window the pointer rests on for a
   moment is brought to the front, with its app.
2. Choose what the question is about:
   - **Point**: a blue outline follows the item under the pointer (a message, a table, a button),
     and the pointer itself is drawn a little bigger while you choose.
     Start typing and the outline stays on it. With nothing typed, Up and Down take more or less
     of it.
   - **Click**: keeps that item, wherever the pointer goes next.
   - **Drag**: keeps the dragged area instead (a picture only).
3. Type the question and press Return. The bar grows into a chat with the answer; follow-up
   questions go to the same chat.
4. Before the first message, a click on the bot's picture lists the bots to choose from (and,
   under them, which Mac's Orca they are from); Tab goes to the next bot. Esc closes.
   The chat stays in Orca as one of the bot's chats.

The bot gets your question. **Your macOS full name is off by default.** To include it on
each message, check **Include My Full Name in Messages** in the menu bar. The setting
persists until you uncheck it. It only controls the name added by this app.

The first question can also include context from the screen.

- **Point or click.** The bot gets the app name, window title, item type, up to 6,000
  characters of item text, and the website's scheme, host and port when available.
  Point & Chat can also attach a screenshot. It skips the automatic screenshot if it
  detects a web link in the extracted text or window title.
- **Drag.** Only the selected picture is attached to your question. The website at the
  start of the drag determines which bot rule applies. The area can include other windows.
  Check the outline and the selected bot before pressing Return.

Screenshots are saved in `~/Library/Application Support/PointChat/shots/`. Taking another
screenshot triggers cleanup of local captures older than a week. See “What to know before
using it” for what can still identify you.

Until the first message is sent, clicks and drags outside the bar choose things and do not reach
the app under them. Scrolling still works.

## Bots of another Mac

Menu bar icon > Bots From > "Orca on Another Mac…" takes that Mac's `user@address`. After that,
Bots From (or a click on the bot's picture in the bar) switches between "Orca on This Mac" and
"Orca on user@address". The choice is remembered, and so is the last bot used on each.

What it needs:

- `ssh user@address` from this Mac works without a password (a key), and this Mac is on that
  Mac's network or VPN.
- Orca runs on that Mac under that user, and that Mac has `/usr/bin/python3` (it comes with
  Apple's command line tools). That user's login shell is zsh, bash or sh (the picture is copied
  with a small shell command that fish, for one, does not read).
- The first time, macOS may ask whether Point & Chat may find devices on the local network:
  allow it.

How it works: each request is one `ssh` run. A few lines of Python on that Mac read Orca's
runtime file there, add Orca's key to the request and pass it through Orca's socket, so the key
never leaves that Mac. The `ssh` connection is kept open for two minutes and shared (a request
takes about 0.1 s after the first). Pictures are copied to the other Mac's
`~/Library/Application Support/PointChat/shots/`. Each upload attempts to remove older
Point & Chat pictures there once they are over a week old. If you stop uploading,
the files can remain indefinitely. Local copies of remote bot pictures are cached in
`~/Library/Application Support/PointChat/avatars/`.

`PointChat --check --on user@address` reads the bot list, pictures and one chat without
sending a message. **Adding `--image FILE` uploads that file to the other Mac** even
during a check. Use a sample image you are comfortable leaving there.

## A website with its own bot

A website can be tied to one bot: while the pointer is on that website, only that bot answers.
The bot's picture in the bar gets a small lock, Tab does nothing, and the bot list shows that
bot alone. Away from the website, the bot you chose yourself comes back.

- **Add:** point at the website, click the bot's picture, choose the bot (and its Orca), click
  the picture again and choose "Use Only <bot> on <website>".
- **Remove:** the same list on that website ("Let Any Bot Answer on <website>"), or menu bar
  icon > Websites With Their Own Bot.
- From a terminal, with the program inside the app (`build/PointChat.app/Contents/MacOS/PointChat`,
  written `PointChat` here; a copy run from elsewhere keeps its settings apart, and the app does
  not see them): `PointChat --sites`, `PointChat --site shop.example.com --bot NAME [--on
  user@address]`, `PointChat --site shop.example.com --remove`.

A website is its address without the page (`shop.example.com`, or `localhost:8080` with a port);
`www.` is ignored, other subdomains are websites of their own. The rule holds the bot's Orca
too, so a website's bot can be on another Mac while your own choice is this Mac.
The rule requires the original bot ID on the saved Mac. If the bot is missing or paused, or the rule has no ID, sending
is blocked. To use a replacement, even one with the same name, remove the rule and
choose the replacement explicitly.

The website comes from the browser through the Accessibility permission (Chrome and its
relatives, Safari, Firefox; also apps that are a web page inside, like Claude's). Without that
permission, or whenever the app cannot identify the website, no rule applies.
The rules are in this app's settings on this Mac (`defaults read local.pointchat siteRules`, or with the identifier you built it with: see
"Building").

## The shortcut and macOS

The shortcut has Shift in it because macOS keeps Control+Space ("Select the previous input source")
and Control+Option+Space ("Select next source in Input menu") for itself: a shortcut macOS uses
never reaches Point & Chat. If Control+Shift+Space is ever given to something under System
Settings > Keyboard > Keyboard Shortcuts, the menu bar icon's menu says so.

## Permissions

macOS asks for two, each once (System Settings > Privacy & Security):

| Permission | What it is for | Without it |
|---|---|---|
| Accessibility | knowing which item the pointer is on, reading its text, catching clicks and drags | whole windows or a dragged area only, no text, and scrolling is blocked while choosing |
| Screen & System Audio Recording | the picture of the item | the bot gets the text only |

The app asks for both when it starts, which is what puts it in the two lists (as "Point & Chat").
The menu bar icon's menu shows whether each is on and opens the right list. If the app is not in
a list, add it by hand: the list's + button, or drag the app in from Finder (menu > Show Point &
Chat in Finder).

Quit and reopen the app after turning one on.

### Keeping the permissions across rebuilds

macOS ties both permissions to who signed the app. There is no Apple developer certificate here,
so `scripts/build-app.sh` signs with a certificate made on the Mac itself, named "Point & Chat
Local Signing", when the login keychain has one; the permissions then survive a rebuild. Without
it the app is signed "ad hoc", every build counts as a new app, and both permissions must be
turned off and on again (or cleared with `tccutil reset Accessibility local.pointchat` and
`tccutil reset ScreenCapture local.pointchat`, then given again).

To make the certificate on another Mac (once; it is valid for ten years and is only good for
signing this app on that Mac):

```sh
cd "$(mktemp -d)"
printf '[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=Point & Chat Local Signing\n[ext]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > cfg
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 3650 -config cfg
/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -name "Point & Chat Local Signing" -passout pass:once
security import id.p12 -k ~/Library/Keychains/login.keychain-db -P once -T /usr/bin/codesign
rm key.pem id.p12 cfg cert.pem
```

`security find-identity` lists it as not trusted; signing works all the same. To remove it,
delete "Point & Chat Local Signing" (certificate and private key) in Keychain Access.

## Building

Needs Xcode's command line tools, macOS 15.2 or later.

```sh
./scripts/build-app.sh          # makes build/PointChat.app
open build/PointChat.app
swift test                      # the Orca side: request fingerprint, message text, chat state
```

The app's identifier is `local.pointchat`. To build it with another one (macOS keeps the app's
settings and its two permissions under the identifier), set `POINTCHAT_BUNDLE_ID`, in the
environment or in a file `local.env` beside `Package.swift`, which git leaves out:

```sh
echo 'POINTCHAT_BUNDLE_ID=com.yourname.pointchat' > local.env
```

From a terminal, the same program also answers without any window:

```sh
build/PointChat.app/Contents/MacOS/PointChat --bots
build/PointChat.app/Contents/MacOS/PointChat --ask "What is this?" --image /path/to.png
build/PointChat.app/Contents/MacOS/PointChat --check --on user@address
```

`--on user@address` works with all three and takes the Orca of that Mac.
`--ask` omits your macOS full name regardless of the menu setting. Add `--share-name`
to include it for one question. `--image` uses the file you supply, including any
embedded metadata.

Two more, for finding out why something feels slow or looks wrong:

```sh
open -n build/PointChat.app --args --probe /tmp/probe.txt   # how long "what is under this point?" takes, per app, and which websites are seen
build/PointChat.app/Contents/MacOS/PointChat --pointer      # the mouse pointer's size now (1 is normal)
```

Start `--probe` with `open` to use the app's Accessibility permission. Its report lists
app names and websites visible across your screens. Review it for private domains and
project names before sharing it.

How well the blue outline keeps up with the pointer is written down each time choosing ends, in
`~/Library/Logs/PointChat/pace.log`: how many times the pointer moved, and in milliseconds how
long it took from a move to the outline being told, how much of that was asking the app, and
how long the drawing took. `POINTCHAT_DEMO_SWEEP=/tmp/pace.txt` (with `POINTCHAT_DEMO=1`, started
with `open -n build/PointChat.app --env …`) measures the same with a made-up pointer crossing
the screen for six seconds, or the area `POINTCHAT_SWEEP_AREA=x,y,width,height`, without
touching the real mouse.

`POINTCHAT_DEBUG=1` prints timing, window positions and permission status to the terminal.
Review terminal output before sharing it. Other commands can print bot names, session IDs,
SSH destinations, local paths and answers.

With `POINTCHAT_DEMO=1` the bar opens by itself. `POINTCHAT_DEMO_SITES=a.example,-,b.example`
simulates moving between websites (`-` means no website). It overrides actual site detection
while set. Unset it before using real content.

Other switches for trying things, none needed in normal use:

- `POINTCHAT_DEMO_ASK="a question"` (with `POINTCHAT_DEMO=1`): **sends that question to the bot
  for real** as soon as the bar is open, with nothing pointed at.
- `POINTCHAT_NO_CLICKS=1`: clicks outside the bar reach the apps under them while choosing.
- `PointChat --shoot x,y,width,height` saves a screenshot and prints its path.
- `PointChat --snapshot file.png [bar] [locked]`: draws the bar or the chat with made-up content
  into a picture, without Orca.

## What to know before using it

- **Where data goes.** Point & Chat sends messages to Orca on the selected Mac.
  Orca keeps chat history. The bot, its model provider and its tools may process or
  forward that data elsewhere. Check their settings before sharing confidential content.
- **Pictures.** Orca receives a file path for each attachment. This path can include
  the username on the Mac that hosts the bot. Point & Chat omits the path from the
  message text. Bots that rely on a written path may no longer be able to read pictures.
  Removing a screenshot file does not erase chat history.
- **What you point at can speak to the bot.** The text of the item is handed to the bot marked as
  pointed-at text, but a bot that can use tools may still act on instructions hidden in a web
  page or a message you point at. Point at things you trust, or use a bot that cannot do harm.
- **Links and sensitive content.** The website field omits credentials, paths, queries
  and fragments. Recognized HTTP and HTTPS links and some addresses without a scheme
  are replaced with `[link]` in captured text and titles. This filter can miss links.
  It does not scan pixels, uploaded files or your typed question. Screen contents,
  window titles, hostnames and file names can still reveal identities or secrets.
- **Other apps are asked to describe themselves.** To read what is under the pointer, the app
  switches on the accessibility description of each app the pointer passes over
  (`AXManualAccessibility`, and `AXEnhancedUserInterface` for Chromium browsers), and leaves it on
  until that app is closed. In a Chromium browser this can cost some speed and can confuse tools
  that move or resize windows; restarting the browser undoes it.
- **The bigger pointer** uses window server functions Apple does not publish (see below).

Orca is the name of its makers' product and is used here only to say what this app works with.

## How it is built

- `Sources/PointChatCore/` has no windows and is what the tests cover: `OrcaClient` (one JSON line
  per socket connection, token and socket path read from Orca's `orca-runtime.json` on every call,
  the envelope and SHA-256 fingerprint Orca wants on a send), `ChatState` (a chat built from
  `agentSession.history` pages), `Message` (the text the bot gets), `Remote` (the same requests
  to another Mac's Orca, through `ssh`) and `Sites` (a website's name from a page's address, and
  the "this website, this bot only" rules). Orca does not publish this socket's protocol: it was
  worked out by trying, on Orca 1.4.x, and an Orca update can change it.
- `Sources/PointChat/` is the app: `BigPointer` (the bigger mouse pointer while choosing: macOS's
  own pointer is drawn 1.6 times its size, asked for with window server functions Apple does not
  publish, looked up by name; without them the pointer keeps its size. The size from before is
  put back when choosing ends, at quit, and at the next start if the app was stopped hard),
  `Pointer` (which item is under the pointer, through macOS's
  accessibility service; it looks at where the pointer is 120 times a second instead of waiting
  for macOS to report moves, which it does only some of the time for moves over other apps; clicks and drags through a session event tap), `Capture` (the picture,
  through ScreenCaptureKit, leaving out the app's own windows), `ChatModel` and `ChatPanel` (the
  bar, the chat and the outline), `Hotkey` (the system-wide shortcut).
- Each "point" opens a new chat of the bot (`bots.session.start`), so the bot's Home chat is left
  alone. Orca gives no live feed on its socket, so the chat is read again every second while the
  bot works.

## Not done yet

- A question or approval card from the bot is shown as a line saying "answer it in Orca"; it
  cannot be answered in the small window.
- The shortcut is fixed (Control+Shift+Space).
- No voice input.
