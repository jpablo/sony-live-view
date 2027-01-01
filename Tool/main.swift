// The command tool. It sends one request to the open app and prints the reply.
import Foundation

let usage = """
Use:
  camera-control status                       show the state of the camera
  camera-control choices <setting>            show the values of a setting
  camera-control set <setting> <value>        change a setting
  camera-control frame <new file.jpg>         save one live view frame
  camera-control photo                        take one photo, and save it
The settings: focus-area, drive-mode, shutter-speed, aperture, iso, exposure-compensation, white-balance,
              d-range-optimizer, file-format, jpeg-size, aspect-ratio
The result: 0 success, 1 problem, 2 no reply from the app, 64 wrong use
"""
func stop(_ code: Int32, _ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(code) }

let args = Array(CommandLine.arguments.dropFirst()), action: Request.Action
switch (args.first, args.count) {
case ("status", 1): action = .status
case ("choices", 2): action = .choices(setting: args[1])
case ("set", 3): action = .set(setting: args[1], value: args[2])
case ("frame", 2): action = .frame
case ("photo", 1): action = .photo
default: stop(64, usage)
}
do {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0); setLimit(fd, seconds: 240)   // A long exposure and its transfer can take minutes.
    guard try withSocketAddress(socketPath, { connect(fd, $0, $1) }) == 0 else { stop(2, "Sony Live View is not open. Open the app first.") }
    try writeAll(fd, try JSONEncoder().encode(Request(action: action))); shutdown(fd, SHUT_WR)
    let reply = try JSONDecoder().decode(Reply.self, from: readAll(fd, limit: 50_000_000))
    guard reply.ok else { stop(1, reply.text) }
    if action == .frame {
        guard let jpeg = reply.jpeg else { stop(2, "The app sent no frame.") }
        try jpeg.write(to: URL(fileURLWithPath: args[1]), options: .withoutOverwriting)
        print("saved: \(args[1])")
    } else { print(reply.text) }
} catch { stop(2, "The result is unknown. \(error)") }
