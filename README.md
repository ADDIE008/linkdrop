# LinkDrop

Send text and files between a phone and a Windows PC over the phone's hotspot,
with no internet. Android uses the app; iPhone uses a page in Safari.

## Install

- **PC:** run `LinkDrop-Setup-1.0.0.exe`. It also lets LinkDrop through the
  Windows firewall, for your local network only. (Without the installer, unzip
  `LinkDrop-1.0.0-windows.zip`, open `linkdrop.exe`, and click Allow if
  Windows asks.)
- **Android:** copy `LinkDrop-1.0.0.apk` to the phone and open it. Android asks
  you to allow installing from that source.
- **iPhone:** nothing to install.

## Use

1. Turn on the phone's hotspot and connect the PC to it.
2. Open LinkDrop on the PC.
3. Android: tap **Scan QR code**. iPhone: scan with the Camera app.
4. Chat, or press **+** to send files.

If the phone cannot connect, press **Phone can't connect?** on the PC.

## Where things are kept

- PC history, trusted phones and settings: `%APPDATA%\LinkDrop`. Uninstalling
  leaves this folder; delete it to remove everything.
- Received files: `Downloads\LinkDrop` unless changed in Settings.

## Building

```powershell
.\installer\package.ps1
```

The APK is signed with this computer's Android debug key. Keep that key
(`debug.keystore`): a phone only accepts an update signed with the same one.
A store release would need its own key.

## Not covered by tests

Real phones, the camera scan, drag and drop, and notifications.
