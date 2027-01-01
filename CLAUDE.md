# Control of the camera

Use `camera-control` to control the Sony a7 III through the open app. The README gives the commands.

- Take a photo only when the user asks for one. One request from the user permits one photo.
- Change a setting only when the user asks for the change, or agrees to it.
- Read `status` before a photo and after each change.
- If the result of a photo is unknown, tell the user. Look in `~/Pictures/Sony Live View` before you offer a second photo.
- To look at the scene, save a frame to a new file and read it. A frame has 1024 x 680 pixels, so it does not show exact focus.
- To look at a RAW photo, make a small copy: `sips -s format jpeg -Z 1600 photo.ARW --out /tmp/photo.jpg`.
- If the app is not open, open it with `open "Sony Live View.app"`. The user must answer a permission request from macOS.
