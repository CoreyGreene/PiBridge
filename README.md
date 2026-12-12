# PiBridge

A two-pane file transfer app for copying files between this Mac and a Raspberry Pi over SSH.
This Mac is on the left and the Pi is on the right. Drag files between the panes, or from Finder or the
Desktop onto the Pi side.

## Build and install

```
./build.sh install
```

This builds the app with Swift (no Xcode project) and installs it to `/Applications/PiBridge.app`.
The icon is `Resources/AppIcon.icon` (open it in Icon Composer to edit). It has the same colors in the Light and Dark icon styles.

## Using it

1. Type the Pi's address (for example `pifi.local`), its user name and the port (usually 22), and choose your
   SSH key. Then click **Connect**.
2. If the Pi doesn't know your key yet, click **Keys → Install My Key on This Pi…**. A Terminal window
   asks for the Pi's password once. After that you connect without a password.
3. Move files in any of these ways:
   - Drag between the panes. Files go into the folder the other pane is showing.
   - Select files, then use the → and ← buttons in the middle.
   - Right-click files and choose Upload or Download.
   - Double-click a Pi file to download it.

Other tools:

- **Keys → Create a New Key** makes an SSH key if you don't have one.
- **Forget This Pi's Host Key** is for a Pi that has been reinstalled.
- The clock menu next to the address lists Pis you've connected to before.

Transfers use Homebrew's `rsync` when both machines have it, which gives progress bars and resumes partial
files. Otherwise they use `scp`. If a name already exists in the destination folder, the app asks before
replacing it. Deleting on the Pi is permanent; deleting on the Mac moves items to the Trash.

## Checking the SSH side

```
swift build && .build/debug/PiBridge --selftest pifi.local corey
```

This connects to the Pi and lists a folder. It then uploads, renames, downloads and deletes files in
`~/pibridge-selftest` on the Pi, and cleans up afterwards. Set `PIBRIDGE_FORCE_SCP=1` to test the scp path.

## Layout

| File | What it does |
|---|---|
| `SSHClient.swift` | Runs ssh, scp and rsync. One shared connection (ControlMaster), file listing, transfers |
| `AppModel.swift` | Connection state, browsing, transfers, keys, drag and drop |
| `LocalFS.swift` | Lists Mac folders and picks file icons |
| `Views/` | The connection bar, the two file panes and the transfer list |
