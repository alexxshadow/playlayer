<p align="center">
  <img src="docs/brand/playlayer-header.jpeg" alt="A mixed reality headset surrounded by flowing pink and purple shapes" width="100%">
</p>

<h1 align="center">
  <img src="docs/brand/playlayer-logo.jpg" alt="Playlayer logo" width="48" height="48" align="middle">
  Playlayer
</h1>

<p align="center">
  <strong>A mixed reality playground for Apple Vision Pro.</strong><br>
  Draw a frame on a wall, describe what goes inside, and pull your creation into the room.
</p>

I ran Playlayer with [Jonas Lamis](https://x.com/jonaslamis) back in 2021. The idea was to let you make things right there in the room, wherever you had space for them. We were a little ahead of the AR tech at the time, and sadly we ended up parking the project.

A few years later, I thought it would be fun to see how much of that original vision I could bring to life with an Apple Vision Pro and a little help from AI.

I have no plans to revive the business. I do have a few ideas for tech demos, though, and I’m hoping to share them here as I go.

## From a picture on the wall to a robot on your desk

Draw a rectangle on a wall and say **“Make me a turquoise robot with amber eyes.”** When the picture appears, draw a second rectangle and pull it out into the room with your other hand.

Now say **“Make this in 3D.”**

Playlayer uses the picture as a reference. Pick up the robot, turn around and drop it onto your desk. Once it lands, pinch with both hands to turn it or change its size while its feet stay put.

You can also make interactive pages and games. Each creation has its own spot in the room.

[Setup](#requirements) · [Gestures](docs/gestures.md) · [Offline tests](#test-without-a-key) · [Troubleshooting](#troubleshooting)

## How it works

The headset handles room tracking, dictation and rendering. A small Node.js relay on your Mac calls OpenAI. The relay keeps the API key on the Mac. The included offline fixture lets you run the tests without an API key.

## Requirements

- A Mac with Xcode 27.3 or later and the visionOS 27 SDK. Open the included Xcode project directly.
- Node.js 26 for the Mac relay. It uses built-in modules, so there is no dependency install.
- For live generation, an OpenAI API project with billing enabled and access to the [configured models](Relay/provider.mjs). Generation can incur charges.
- For real placement, an Apple Vision Pro running visionOS 27 or later, paired with Xcode, plus an Apple development team that can sign your build.

## 1. Set up the OpenAI key on the Mac

From the project root, create a private configuration file outside the checkout. The commands below preserve an existing file.

```sh
mkdir -p "$HOME/.config/playlayer"
cp -n .env.example "$HOME/.config/playlayer/.env"
chmod 600 "$HOME/.config/playlayer/.env"
open -t "$HOME/.config/playlayer/.env"
```

Get a project key from [OpenAI API keys](https://platform.openai.com/api-keys). Paste it after the equals sign **in the private file**, then save. The line should follow this format.

```dotenv
PLAYLAYER_OPENAI_API_KEY=your_key_here
```

The relay reads `~/.config/playlayer/.env` at startup. Keep the key on the Mac. Leave [.env.example](.env.example) blank. Never put a key in an Xcode setting, on the headset or in a Git commit. Restart the relay after changing the file.

## 2. Start the relay

Connect the Mac and headset to the same trusted Wi-Fi network. On the Mac, identify the interface with a private IPv4 address.

```sh
networksetup -listallhardwareports
ipconfig getifaddr en0
```

Replace `en0` with the device listed under **Wi-Fi** on your Mac. Use that same name to start the relay from the project root.

```sh
node Relay/server.mjs en0
```

Keep Terminal open and the Mac awake. Note the address the relay prints. Stop with **Control-C**. Running without the interface argument starts a Mac-only listener.

**Network boundary.** Playlayer uses local HTTP on port `44821`. Computers on the selected subnet can submit requests that use your API budget. Use a trusted private network and keep the port off the public internet. With a new 3D box, Playlayer can send the previous creation with your prompt. Tap the reference chip to leave it out. [Relay data flow, limits and costs](docs/relay.md)

## 3. Build for your Vision Pro

1. Open `Playlayer.xcodeproj` and select the **Playlayer** scheme.
2. Make a local signing file with `cp -n Config/Local.xcconfig.example Config/Local.xcconfig`. Set `DEVELOPMENT_TEAM` to your Apple team ID and `PLAYLAYER_BUNDLE_ID` to a unique reverse-DNS identifier you control. Both test targets inherit the same prefix. Keep this ignored file local.
3. Select the paired Vision Pro in Xcode, enable Developer Mode on the headset if needed and press **Run**. Allow World Sensing and Local Network. For dictation, allow microphone and speech recognition. The keyboard also works.
4. Tap the **Mac** button in the room toolbar, enter the private IPv4 address printed by the relay and select **Connect**. Look for **Mac connected**. You can also use the Mac’s Bonjour name, such as `your-mac.local`. Leave out the port and scheme.

The default bundle ID is `io.3oh.playlayer`. Changing it makes a separate app with its own saved room on the headset. XcodeGen is optional. If you change targets or add source files outside Xcode, update [project.yml](project.yml) and run `xcodegen generate` from the project root.

## 4. Make your first creation

1. Look around slowly until you see a wall grid. Look down over the floor and desk so the horizontal surface count updates.
2. Pinch and drag a rectangle at least 36 × 25 cm, then release. Say “a picture of a turquoise robot with amber eyes” and tap **Create**.
3. Once the picture appears, draw another rectangle. Keep holding the first pinch, pinch inside with the other hand and pull toward yourself. Release both hands.
4. Check the **Previous image** chip. Say “Now make this in 3D” and tap **Create**. Pinch once to carry the result. Drop it over a scanned desk, then use two pinches to turn or resize it in place.

[Gestures, refinements and saved rooms](docs/gestures.md)

## Test without a key

From the project root run the offline Mac tests.

```sh
node --test Relay/test.mjs
```

For the full Xcode suite, run `node Relay/replay.mjs` in one Terminal window. In a second, use the name of your installed Apple Vision Pro simulator below. The fixture binds to loopback only and needs no OpenAI account. Stop it with **Control-C** afterwards.

```sh
xcrun simctl list devices available
xcodebuild -project Playlayer.xcodeproj -scheme Playlayer \
  -destination 'platform=visionOS Simulator,name=Apple Vision Pro' \
  -parallel-testing-enabled NO \
  PLAYLAYER_INITIAL_SCENE=UIWindowSceneSessionRoleApplication test
```

The test setting opens a host window for XCTest. A normal run opens directly into the immersive room. Physical scans, pinch tracking, microphone quality and persistent room alignment need a real headset. [Verification checklist](docs/verification.md)

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Mac unavailable | Confirm the relay is running on the Wi-Fi interface. Re-enter its printed IPv4 address, allow incoming Node connections, and check that Wi-Fi clients can reach each other. |
| Key missing | Check the filename, the key name and that the file is saved as plain text. Restart Node. |
| Connected but generation fails | Check the project’s API access, model availability and billing. The connection check tests relay readiness. It makes no model request. |
| No grid or landing surface | Allow World Sensing, improve the lighting and look directly at the wall, desk and floor. |
| Xcode signing fails | Verify the team ID, unique bundle ID, paired device and enabled development mode. Reopen Xcode after creating the local override. |

## Project map

| Location | Contents |
| --- | --- |
| [App](App) | visionOS scene, gestures, dictation, Mac client and rendering |
| [Core](Core) | Geometry, content validation, sandbox rules and room archive |
| [Relay](Relay) | Node server, model requests, 3D assembly, offline fixtures and tests |
| [Config](Config) | Shared bundle ID and sample private signing overrides |
| [Tests](Tests) and [UITests](UITests) | Room, conversion, WebKit and user-interface checks |
| [docs](docs) | Interaction guide, relay details and verification steps |

The bundled Three.js browser library includes its MIT licence in [three.min.js](App/Resources/three.min.js).
