# Sony Live View

A small Mac app for the Sony a7 III (ILCE-7M3). It shows the live view of the camera through USB.
It also takes photos, and it changes eleven settings:

- Focus Area and Drive Mode
- Shutter Speed, Aperture, ISO, and Exposure Compensation
- White Balance and D-Range Optimizer
- File Format, JPEG Image Size, and Aspect Ratio

The app uses only Apple frameworks. It needs no other software.

## Where the photos go

In the PC Remote mode, the camera sends each new photo to the Mac. The app saves it in `~/Pictures/Sony Live View`, and it
never writes over a file. This is also true for a photo that you take with the shutter button on the camera.

To keep a copy on the memory card, set Still Img. Save Dest. to PC+Camera before you connect the cable. The menu item is
in Setup, PC Remote Settings.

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

## Control from the command line

The app also accepts commands from the tool `camera-control`, so that Claude can control the camera. The app must be open.

```bash
tool="Sony Live View.app/Contents/MacOS/camera-control"
"$tool" status
"$tool" choices white-balance
"$tool" set white-balance Daylight
"$tool" set shutter-speed "1/125 s"
"$tool" set aperture f/8
"$tool" set exposure-compensation "-0.7 EV"
"$tool" frame /tmp/frame.jpg
"$tool" photo
```

Shutter Speed needs the mode M or S on the mode dial. Aperture needs the mode M or A. Exposure Compensation needs the exposure
compensation dial at 0, and in the mode M it also needs ISO AUTO.

The window shows each change. To stop this control, turn off "Let Claude control the camera". The tool uses a socket file
that only your user account can open. There is no network port.

## Limits

- The shutter works only with Single Shooting, in the modes P, A, S, M, and Auto. It does not work with Bulb.
- One real photo is tested: a RAW file in P mode, with PC Only. The other cases are tested only with a simulated camera.

- The app is tested with one camera (firmware 4.01) on macOS 27.0.1 with Apple silicon. Older versions are not tested.
- Shutter Speed, Aperture, and Exposure Compensation are tested on the camera in the mode M: 1 s to 1/8000 s, f/2.8 to f/16, and -0.7 EV
  to 0 EV. The modes P, A, and S are tested only with a simulated camera.
- ISO and Exposure Compensation change in single steps, at 0.7 to 0.9 seconds for each step.
- Shutter Speed and Aperture change by several steps in one command. The camera can do only a part of them, so the app asks for the
  rest. Each command takes about 1 second. A change from 1/40 s to 1/8000 s took 3 seconds.
- The camera does not report a list of shutter speeds and apertures. The app shows the standard values, and some of them can be outside
  the range of the lens. The camera then stops at its limit, and the app shows the real value.
- A JPEG choice in File Format also sets the JPEG quality.
- A change to Aspect Ratio can move the focus point to the center.
- The app does not offer the ISO values for noise reduction with several frames.

## Safety rules in the code

- The app can change only the eleven settings. The list of commands in `Camera.swift` is closed.
- A press of the shutter needs a `PhotoPermit`. The app makes one only after a check of the camera state.
- One request gives one press. The app never repeats a press, and it always releases the button.
- The app asks for a photo only when the camera reports one. A wrong request can crash the camera.
- The app writes only a value that the camera offers at that moment. For the settings that accept only steps, it sends only a number
  of steps up or down. Only `Reading` in `Settings.swift` can make a `Choice`.
- The steps stop when the value does not move, when it moves away from the target, when a single step passes the target, or when the
  camera does not permit the change.
- The window shows the values that the camera reports. A change is complete only when the camera shows the new value.
- One loop in `Model.swift` sends all commands, so two commands never run at the same time.

## Files

| File | Content |
|---|---|
| `Settings.swift` | The settings, the value names, and the decisions. It has no effects. |
| `Camera.swift` | The USB connection and the list of commands |
| `Change.swift` | The change of one setting, by a write or by steps, and the check after it |
| `Photo.swift` | The check before a photo, the press, and the transfer to the Mac |
| `Model.swift` | The loop that reads frames and does each job |
| `Wire.swift`, `Control.swift`, `Tool/main.swift` | The messages, the app side, and the command tool |
| `ContentView.swift`, `App.swift` | The window and the app |
| `Tests/data/ilce-7m3-properties.bin` | Property data that the camera sent, for the tests |

## Tests

```bash
./test.sh          # recorded data and a simulated camera
./test.sh window   # also the window with recorded data, with no camera
./test.sh camera   # also the window with the camera, with no change to a setting
./test.sh change   # also two changes, and the app restores each value
```

## Source of the command codes

The names of the commands and of the values come from [libgphoto2](https://github.com/gphoto/libgphoto2) and from the
menus of the camera.

## License

This project has the [MIT license](LICENSE).
