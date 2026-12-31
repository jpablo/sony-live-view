# Sony Live View

A small Mac app for the Sony a7 III (ILCE-7M3). It shows the live view of the camera through USB.
It also changes eight settings:

- Focus Area and Drive Mode
- ISO, White Balance, and D-Range Optimizer
- File Format, JPEG Image Size, and Aspect Ratio

The app uses only Apple frameworks. It needs no other software.

## Before you take photos

This app does not save photos, and it has no shutter command. In the PC Remote mode, the camera sends new photos only to
the computer, unless you change Still Img. Save Dest. Before you take photos, close the app and set USB Connection to
Mass Storage.

## Use

You need macOS 15 or later, and the Apple developer tools (`xcode-select --install`).

1. On the camera, set USB Connection to PC Remote.
2. Connect the camera to the Mac with a USB cable.
3. Close other programs that use the camera.
4. Build the app and open it:

```bash
./build.sh
open "Sony Live View.app"
```

macOS asks if the app can access files on a removable volume. A USB camera is in that group, so the app needs this
access to use the camera. macOS can ask again after each build, because the signature of the app changes.

Choose a value in a menu. The app changes the camera, reads the value back, and shows the result.

## Limits

- The app is tested with one camera (firmware 4.01) on macOS 27.0.1 with Apple silicon. Older versions are not tested.
- ISO changes in single steps, at about 0.7 seconds for each step.
- A JPEG choice in File Format also sets the JPEG quality.
- A change to Aspect Ratio can move the focus point to the center.
- The app does not offer the ISO values for noise reduction with several frames.

## Safety rules in the code

- The app can write only the eight settings. The list of commands in `Camera.swift` is closed.
- The app writes only a value that the camera offers at that moment. Only `Reading` in `Settings.swift` can make a `Choice`.
- The window shows the values that the camera reports. A change is complete only when the camera shows the new value.
- One loop in `Model.swift` sends all commands, so two commands never run at the same time.

## Files

| File | Content |
|---|---|
| `Settings.swift` | The settings, the value names, and the decisions. It has no effects. |
| `Camera.swift` | The USB connection and the list of commands |
| `Model.swift` | The loop that reads frames and applies changes |
| `ContentView.swift`, `App.swift` | The window and the app |
| `Tests/data/ilce-7m3-properties.bin` | Property data that the camera sent, for the tests |

## Tests

```bash
./test.sh          # the decisions, with recorded data and no camera
./test.sh camera   # also the window with the camera, with no change to a setting
./test.sh change   # also two changes, and the app restores each value
```

## Source of the command codes

The names of the commands and of the values come from [libgphoto2](https://github.com/gphoto/libgphoto2) and from the
menus of the camera.
