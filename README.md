# Dad's Garage

A native iOS 17+ read-only OBD-II dashboard and virtual engine lab, built as a birthday gift. The default profile is a 2001–2002 Toyota Tundra with the 4.7L 2UZ-FE V8. Generic SAE OBD-II remains the compatibility baseline.

## Status at a glance

### Verified on the development Mac

- `swift run verify-core` compiles and passes for PID parsing, supported-PID masks, DTC decoding, kinetic energy, and stale-data event suppression
- Every Swift source passes `swiftc -frontend -parse`
- `xcodegen generate` produces `DadsGarage.xcodeproj`
- The generated `Info.plist` passes `plutil -lint` and includes Bluetooth permission strings plus `bluetooth-central` background mode
- No paid API, server, analytics SDK, package dependency, or external runtime service is used

### Implemented but not yet device-tested

- Five-tab SwiftUI shell: Dashboard, Diagnostics, Sounds, Physics, and Garage
- Full demo provider with engine, RPM, speed, throttle, temperature, voltage, load, and MIL controls
- Sensor explorer with value, unit, source, quality, update rate, and history graph
- Standard PID parsing/discovery, response validation, DTC decoding, and stale-data safety
- CoreBluetooth adapter discovery, remembered adapter, reconnection, ELM327 setup, and live polling of advertised standard OBD-II parameters
- Four-stroke AVAudioEngine synthesizer with smooth RPM/load control and configurable virtual engine profiles
- Editable per-event sound assignments with threshold, volume, cooldown, pitch, enable, and preview controls
- Personal WAV, MP3, M4A, and AIFF import copied into the app's local sound library
- 2UZ-FE baseline: V8 and documented firing order `1-8-4-3-6-5-7-2`
- Parked/simulation audio gate, master mute, audio route display, AirPlay route picker, and media mixing
- Local trip sample/CSV and kinetic-energy calculation foundations

### Not yet complete

- Full iOS build/test: this development Mac currently has Command Line Tools but not full Xcode
- Physical Veepeak/Tundra connection and characteristic validation
- Automatic playback is wired for engine start/stop, RPM rise, acceleration, hard deceleration, speed crossings, throttle changes, and extended idle
- Real FFT frequency spectrum, recorded trip playback UI, SwiftData vehicle/trip persistence, VIN/readiness UI, and physical polling validation
- Verified Toyota-enhanced request addresses for transmission data or live per-cylinder misfire counters

## Safety and truthfulness

The transport only sends ELM setup commands and documented read-only OBD requests. There is no code clearing, actuator control, ECU programming, raw CAN injection, or vehicle-setting change. Entertainment audio is gated to parked or simulation mode. A disconnected or stale stream cannot trigger effects.

The app labels data as measured, calculated, estimated, simulated, or unavailable. It discovers supported Mode 01 PIDs before polling. Toyota enhanced parameters are not sent unless a documented, model-year-correct command is added to an allow-list and the ECU confirms support. Transmission temperature and live per-cylinder misfire counters are therefore not claimed today; standard DTCs P0300–P0308 can still be reported when the ECU stores them.

## Live sensor coverage

With the vehicle parked and ignition on, open **Garage** and turn off **Demo mode**. The app looks for a compatible BLE ELM327-style adapter. Open **Dashboard → Browse supported OBD-II parameters** to see the vehicle’s list.

The app follows the standard Mode 01 support pages reported by the vehicle and polls each advertised data PID. Known PIDs show a value and unit. Pages and data reported by multiple controllers are combined, and raw replies are available in the sensor details. A parameter with no current reply stays listed with its availability status.

This covers the standard J1979 Mode 01 interface. Manufacturer-specific modules, proprietary signals, and OBDonUDS-only vehicles need separate support.

## Tundra coverage notes

The verified generic definitions include RPM, speed, load, throttle, coolant and intake temperatures, manifold pressure, runtime, voltage, ignition timing, mass air flow, both-bank short/long fuel trims, and four conventional oxygen-sensor voltage slots. Each is displayed only when the vehicle's support bitmap reports it. On the 2UZ-FE, Bank 1 is the bank containing cylinder 1; Sensor 1 is upstream and Sensor 2 downstream.

ISO 9141-2 is only 10.4 kbit/s and ELM adapters add latency, so the scheduler metadata prioritizes RPM/speed, then load/throttle, while temperatures, long-term trims, runtime, and voltage update more slowly. Actual rates adapt to successful response timing.

There is no meaningful 2001-versus-2002 enhanced-PID claim in this app yet. That is deliberate: available service documentation verifies sensor/DTC concepts but does not establish safe public request addresses for every Toyota hand-held-tester data-list item. Real adapter testing should record supported PID bitmaps and responses for each model year before expanding the allow-list.

## Requirements

- macOS capable of running Xcode with the iOS 17 SDK or newer
- Full Xcode from Apple (not only Command Line Tools)
- Git
- An Apple ID for automatic signing to a physical iPhone
- Optional: Homebrew and XcodeGen 2.49+ only when changing `project.yml`; the committed `.xcodeproj` builds without XcodeGen
- For hardware work: iOS 17+ iPhone, Veepeak OBDCheck BLE, and an OBD-II vehicle

There are no Swift Package Manager, CocoaPods, Carthage, paid API, or server dependencies.

## Clone and open on another Mac

```sh
git clone https://github.com/coopermeyer465-prog/dads-garage.git
cd dads-garage
open DadsGarage.xcodeproj
```

The committed Xcode project is ready to open. Do **not** run XcodeGen unless you intentionally change the project structure.

## Exact Xcode setup

1. Install full Xcode from Apple's Mac App Store (command-line tools alone cannot build an iOS app).
2. Open Xcode once, accept its license, and install the iOS 17+ platform if prompted.
3. In Terminal, select full Xcode and finish first-launch components:

   ```sh
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   xcodebuild -runFirstLaunch
   ```

4. Open `DadsGarage.xcodeproj`.
5. For a simulator build, no signing choice should be necessary. Select an installed iPhone simulator and press Run.
6. For a physical iPhone, select the **DadsGarage** project → **DadsGarage** target → **Signing & Capabilities**, enable **Automatically manage signing**, and select your Apple ID team. Change `com.dadsgarage.app` to a unique bundle identifier only if Xcode reports it is unavailable.
7. Connect and trust the iPhone, enable Developer Mode if iOS asks, select the device, and press Run. Bluetooth adapter testing requires the physical iPhone.

### Optional project regeneration

Only needed after adding/removing source targets or changing `project.yml`:

```sh
brew install xcodegen
xcodegen generate
```

Commit both `project.yml` and the regenerated `DadsGarage.xcodeproj`.

## Build commands

List available simulators if the example device name is unavailable:

```sh
xcrun simctl list devices available
```

Compile for any installed iOS Simulator without signing:

```sh
xcodebuild \
  -project DadsGarage.xcodeproj \
  -scheme DadsGarage \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Run native unit tests using an installed simulator name:

```sh
xcodebuild \
  -project DadsGarage.xcodeproj \
  -scheme DadsGarage \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  test
```

Run the framework-independent verification executable on macOS:

```sh
swift run verify-core
```

## Testing

The original development Mac's standalone Swift toolchain lacks XCTest/Testing modules, so the native iOS test target has not yet run there. The framework-independent verification executable has run successfully:

```sh
swift run verify-core
```

It checks RPM parsing, supported-PID bitmaps, DTC decoding, physics, and stale-data event suppression. Once full Xcode is selected, use the native test command above.

## Remaining work, in recommended order

1. Run the simulator build and native XCTest suite with full Xcode; fix any iOS SDK or Swift concurrency diagnostics.
2. Confirm demo dashboard, sound import, per-event Preview, route picker, and virtual engine bench on a physical iPhone.
3. Validate Veepeak BLE service/characteristic discovery and save the actual GATT layout without assuming UUIDs.
4. Capture ELM initialization and `0100`, `0120`, and `0140` responses from the 2001–2002 2UZ-FE truck.
5. Validate discovery and live polling against the physical adapter and compare the displayed readings with a trusted scan tool.
6. Tune default event thresholds using recorded simulation and parked hardware sessions; confirm false-positive resistance.
7. Add SwiftData vehicle profiles/trips, playback, CSV share sheet, VIN/readiness decoding, and a real FFT display.
8. Add only documented Toyota-enhanced read-only requests and validate each against a trusted scan tool.

## Hardware validation checklist

1. Plug in the Veepeak and turn ignition on; do not pair it in iOS Settings.
2. In Garage, turn Demo Mode off and tap Find Veepeak adapter.
3. Confirm the discovered service/characteristic pair supports a serial write plus notification path.
4. Save raw initialization and `0100/0120/0140` responses for both a 2001 and 2002 truck.
5. Compare every displayed reading with a trusted scan tool at idle; verify both banks and all four O2 locations.
6. Measure request latency, then tune the scheduler without exceeding the older ISO 9141-2 bus's practical rate.

## Known limitations

- Full iOS compilation and native XCTest remain unverified until full Xcode is installed and selected.
- The manufacturer confirms BLE operation but does not publish service/characteristic UUIDs. The app intentionally discovers and validates characteristics rather than hard-coding unverified community UUIDs.
- An active parked sound session can play with the screen locked or another app open. Background Bluetooth delivery depends on iOS and the adapter connection.
- Automatic event playback is implemented but still requires an iPhone audio test and threshold tuning. It preempts overlapping effects, honors cooldowns, and is disabled when muted, moving outside simulation, stale, or disconnected.

## Research basis

- Veepeak's OBDCheck BLE support/product documentation: iOS connects inside the app over BLE; the adapter is ELM327-compatible.
- Apple Core Bluetooth background/state-restoration documentation: background execution is limited and system-controlled.
- Toyota service information for the 2UZ-FE firing order and Bank 1/Bank 2, Sensor 1/Sensor 2 identification.
- SAE J1979 standard Mode 01 formulas for generic sensor decoding.

Built for Dad.
