# Sightless OS on the iPhone 6s (milestone 2)

Sightless OS is Andrew's Android 17 port for the iPhone 6s (A9, Apple `n71`,
Samsung, 32 GB). Milestone 2 adds the A9 PowerVR GPU path, the hardware
buttons, speaker audio, Wi-Fi and Bluetooth. Cellular is off
(`ro.radio.noril=1`).

The first Android boot tries the PowerVR GPU (Mesa PowerVR Vulkan + zink
GL/EGL) and falls back to CPU drawing (ANGLE EGL/GLES + SwiftShader) when
the GPU probe does not pass. The probe checks a real PowerVR Vulkan device
and a zink GLES2 pbuffer draw. The choice is logged on the phone in
`/metadata/n71logs/graphics.mode` and `/metadata/n71logs/gpu-probe.txt`.

Sightless OS is made for a blind user. TalkBack and the eSpeak NG speech
engine are not in the Cuttlefish image, so the build downloads them and puts
them in the payload. First boot installs them, turns TalkBack on, removes the
lock screen, and plays a chime and a spoken line when the home screen is up.
The CPU fallback stays in place; a phone that boots with sound is worth more
than one that hangs on the GPU.

**Status:** build scripts and device files are written; userspace builds and
phone runtime are not tested yet (see "Untested" below).

## What you need

- A Mac with about 50 GB of free space, Homebrew or MacPorts, and a
  Lightning cable. A USB-A cable through an adapter works best.
- Every boot needs the Mac and the cable. The phone cannot boot alone.
- A loose Lightning port makes DFU and flashing unreliable. Keep the cable
  still.
- On macOS, if the phone is not seen, open System Settings > Privacy &
  Security > Allow accessories to connect and set it to Always.

**Installing erases iOS.** Andrew confirmed erasing is OK and no backup is
needed for his phone. On any other phone, back up first.

## Get the project on the Mac

The project is on GitHub at https://github.com/s727276/android-6s and it is
private. Sign in to GitHub on the Mac first (for example in Safari). Then
open Terminal and run these lines one at a time:

```
cd ~
git clone https://github.com/s727276/android-6s.git
cd android-6s
```

When `git` asks for a username, type `s727276`. When it asks for a password,
use a GitHub personal access token with read access to this repository
(GitHub: Settings > Developer settings > Personal access tokens >
Fine-grained tokens). The Mac keeps it in Keychain after the first clone.
The clone is small and quick.

You can also download the project as a zip from the repository page: click
**Code**, then **Download ZIP**, then unzip it and open Terminal in the
`android-6s` folder.

## Mac commands, in order

Run one line at a time and wait for each to finish.

```
cd ~/android-6s
```

### 1. Tools and Linux build VM (first time, or again after this milestone)

```
sh steps/1-setup-mac.sh
```

Installs the Mac build tools, creates the Linux VM, and builds
`remote_boot`. New in milestone 2: `llvm`, `libclc`, `spirv-tools`,
`spirv-llvm-translator`, `pkg-config` and `glslang` on Homebrew (needed for
Mesa's host compiler tools), plus `unzip` in the VM. With MacPorts, install
those host tools yourself if `build-android.sh` reports one missing.

Mesa also needs Python modules (`mako`, PyYAML, `packaging`). Homebrew
Python does not include them. `build-android.sh` checks for them and makes
a small Python environment in `.cache/mesa-py` when they are missing. You
do not need to run `pip` yourself.

### 2. Download Apple files, build everything, fetch Android

```
sh build.sh
```

This runs three steps:

- `steps/2-get-apple-files.sh` downloads only the needed parts of the
  official iOS 15.8.8 (19H422) restore for `iPhone8,1` and the iOS 16.7.10
  (20H350) iPad restore: `N71.mtprops`, `BlueTool`, the 4350 Wi-Fi firmware
  tree, and the j71tap kernelcache. It builds `n71-fwstart.z2fw`, extracts
  `gfx-s8003.bin` (PowerVR), the three Bluetooth HCD files, the 34 Wi-Fi
  files, and checks every output against the SHA256 values in
  `kernel/firmware.json`.
- `steps/3-build.sh` runs `tools/build-android.sh`:
  it downloads Android NDK r30 if missing, builds Mesa's host compiler tools
  from OrchardLinux/mesa `v27.0.0.15` (commit `73b2de9`) with
  `gpu/mesa/0001-u-gralloc-fallback-linear.patch`, cross-builds Mesa for
  Android aarch64 (PowerVR Vulkan, zink, EGL/GLES2), compiles `n71keys`,
  `n71bt` and `n71gpu-test`, copies the GPU test and boot cue APKs into
  `out/payload/`, and runs `tools/get-accessibility.sh`, which downloads
  TalkBack 15.1 and eSpeak NG 1.52 from F-Droid with SHA256 checks. It then
  builds the kernel in the VM: Orchard kernel
  v0.4.5 (`6f022a9`) with `kernel/apple-z2-n1-reply-delay.patch` and
  `kernel/apple-adbe-vkms-name.patch`, all needed firmware built in, and
  the 6s DTBs. Last it builds m1n1.
- `steps/4-get-android.sh` downloads Google Cuttlefish Android 17 build
  `16968706`, extracts the CPU fallback libraries from `super` (ANGLE
  `libEGL_angle.so`, `libGLESv2_angle.so`, and the APEX
  `vulkan.pastel.so`), builds the ODM image and the 256 MiB `metadata`
  payload image, and writes them into the images.

Build time is about 45 to 90 minutes, depending on the Mac.

### 3. Install on the phone (erases iOS)

```
sh install.sh
```

It asks you to type `ERASE` and press Return. It writes nothing before
that. After `ERASE`:

1. Starts a Linux RAM session. Put the phone in DFU mode: hold
   **Home + Power** for 10 seconds, let go of **Power**, keep holding
   **Home** for 5 seconds, then let go.
2. Reads the storage size, writes the partition table (misc 4 MiB,
   **metadata 256 MiB**, super 8 GiB, userdata the rest), the Android
   `super` image, and metadata. It writes only to `nvme0n1` and never to
   `nvme0n2` through `nvme0n7`. Each write is checked (`WGET=0 DD=0`, and
   metadata size 524288 sectors).
3. Asks for DFU mode again, then starts Android.
4. Waits for Android boot complete. The first boot uses the GPU when the
   probe passes, else CPU drawing, and is slow in either case.

Do not unplug the phone while it flashes. Do not use the phone's storage
while it is being written.

### 4. Start Android again later

```
sh start.sh
```

Every start needs the Mac and cable. Put the phone in DFU mode when it
says to. Logs are saved to `logs/`. To boot Linux and collect logs:

```
sh start.sh logs
```

### 5. Check the GPU test app

`n71apps.sh` installs the GPU test APK on first boot. To launch it through
the debug USB network:

```
sh tools/phone.sh 'am start -n org.sightless.gputest/.MainActivity'
```

It draws a rotating red triangle and a sliding green square, and shows the
GL renderer and frame count in text and in logcat (tag `N71GPUTest`). The
command-line probe runs at every boot; its result is in
`/metadata/n71logs/gpu-probe.txt`, and the selected mode is in
`/metadata/n71logs/graphics.mode` (`GPU` or `CPU`).

## What you hear on a good boot

- **While Android boots:** no sound. The first boot takes several minutes
  because Android prepares its data. Silence means it is not finished yet.
- **Home screen is up:** a two-tone chime (low tone, then a higher tone,
  about 0.7 seconds).
- **Right after the chime:** a voice says **"Sightless OS is ready."** This
  uses the eSpeak speech engine, not a recording.
- **After that, TalkBack speaks:** it announces the home screen and reads
  items as you move through them. Swipe right or left to move, double-tap to
  activate, and swipe down then left for Back, as in standard TalkBack.
- **Volume up/down:** changes the media volume. TalkBack speech and the boot
  cue use the media volume, so these keys change how loud they are.
- **No chime, no voice:** Android did not reach the home screen, or the
  access script or audio failed. Check `/metadata/n71logs/access.log`,
  `apps.log`, `audio.log` and `gpu-probe.txt` on the phone.
- **Chime but no voice:** sound works, but eSpeak or TalkBack failed to
  start. Check `logcat` for `N71BootCue`, `TtsService` and `TalkBack`.
- **Voice without the chime:** should not happen; the chime plays first.

The GPU probe still runs at every boot. If it fails, Android uses the CPU
fallback and still boots with sound. The boot sequence does not wait on the
GPU.

## How the pieces work

- **GPU:** kernel has `CONFIG_DRM_POWERVR` and `gfx-s8003.bin` built in;
  ADBE reports the `vkms` driver name so minigbm's dumb-buffer backend
  accepts `/dev/dri/card0`. Userspace on `/metadata/n71/gpu` holds
  `libEGL_mesa.so`, `libGLESv2_mesa.so`, `libgallium_dri.so` (zink) and
  `vulkan.powervr.so`. `n71graphics.sh`, run from `on init`, bind-mounts
  them over placeholders in `/odm/lib64`. Boot args set
  `hardware.egl=mesa` and `hardware.vulkan=powervr`; props
  `debug.mesa.pvr.i.want.a.broken.vulkan.driver=1` and
  `debug.mesa.loader.driver.override=zink` enable the PowerVR and zink
  paths.
- **CPU fallback:** if the probe fails, the same script bind-mounts ANGLE
  `libEGL_angle.so` and `libGLESv2_angle.so` over
  `/odm/lib64/egl/libEGL_mesa.so` and `libGLESv2_mesa.so`, `libGLESv2_angle.so`
  over the `libGLESv2_angle.so` placeholder, and `vulkan.pastel.so` over
  `/odm/lib64/hw/vulkan.powervr.so`.
- **Buttons (`n71keys`):** grabs `gpio-keys`, creates a uinput keyboard.
  Home short press = `KEY_HOMEPAGE` (HOME), Home held 500 ms = one
  `KEY_APPSELECT` (recents); volume, mute and power pass through. There is
  no physical Back; on-screen Back and TalkBack's swipe down then left
  stay as stock Android.
- **Audio:** kernel has the CS35L19 speaker codec and simple-audio-card
  (card 0 = "iPhone Speaker", PCM0, 48 kHz). `n71audio.sh` sets
  `Speaker Volume` to 204 (0 dB) once `/dev/snd/controlC0` exists. The ODM
  binds its own `primary_audio_policy_configuration.xml` over
  `/vendor/etc/primary_audio_policy_configuration.xml`; its Speaker output
  uses `CARD_0_DEV_0`, which the Cuttlefish audio HAL parses.
- **Wi-Fi:** brcmfmac and the 4350 firmware for s-C2/s-C5 are built in.
  `n71wifi.sh` waits for `wlan0` and restarts `vendor.wifi_hal_legacy`.
- **Bluetooth:** hci_bcm and the BCM HCD files are built in. `n71bt`
  creates a PTY at `/dev/n71bt` and bridges the Cuttlefish Bluetooth HAL's
  H4/IDC frames to hci0's `HCI_CHANNEL_USER` socket. The HAL gets
  `vendor.ser.bt-uart=/dev/n71bt`.
- **Accessibility and boot cue:** `n71access.sh` runs once when
  `sys.boot_completed=1`. It calls `n71apps.sh` to install the boot cue APK,
  eSpeak, TalkBack (`com.android.talkback`,
  `com.android.talkback/com.google.android.marvin.talkback.TalkBackService`)
  and the GPU test APK from `/metadata/n71`. It disables the lock screen,
  sets `tts_default_synth=com.reecedunn.espeak`, writes TalkBack into
  `enabled_accessibility_services` and sets `accessibility_enabled=1`.
  Then it waits for TalkBack and the launcher, and starts
  `org.sightless.bootcue/.CueActivity`. That activity plays a synthesized
  chime and speaks "Sightless OS is ready" through eSpeak.
- **Storage:** super holds Android; `metadata` (256 MiB ext4) holds the
  payload at `/n71`. Logs go to `/metadata/n71logs` so logging never
  changes the payload.
- **Sightless OS name:** set in `/odm/etc/build.prop` (`ro.product.brand`,
  `ro.product.model`, `ro.product.manufacturer`).
- **No cellular:** `ro.radio.noril=1`.

## Restore iOS 15

Restoring erases Android and puts iOS 15 back. It does not repair or
change the hardware.

1. Connect the phone to the Mac and open Finder.
2. Put the phone in DFU mode: hold **Home + Power** for 10 seconds, let go
   of **Power**, keep holding **Home** for 5 seconds, then let go.
3. Finder says there is a problem with the iPhone. Click **Restore**.
   Do not click **Update**.
4. To use a downloaded file, hold **Option** and click **Restore**, then
   choose the iOS 15.8.8 restore file for the iPhone 6s:
   `iPhone_4.7_15.8.8_19H422_Restore.ipsw`
   (Apple link: https://updates.cdn-apple.com/2025FallFCS/fullrestores/122-77510/5D4563BF-445C-4D8D-AF56-0BAC336265F3/iPhone_4.7_15.8.8_19H422_Restore.ipsw)

Restoring needs Apple's signing server to sign iOS 15.8.8 at that time.
If signing has stopped, Finder will not restore it.

## Untested

Tested here: `get-firmware.py` against the real extracted Apple files (all
38 outputs matched SHA256); the GPU test and boot cue APKs compile, link,
sign and verify; `get-accessibility.sh` downloads TalkBack and eSpeak and
checks their SHA256; CPU library extraction from `super`; ODM EROFS build
fits 520192 bytes; metadata ext4 build with 256 MiB holds all payload files;
both kernel patches apply to the Orchard tree; shell and XML syntax.

Not yet run or compiled:

- Mesa PowerVR Vulkan + zink cross build on the Mac (`build-android.sh`)
  and its host tools build.
- Compiling `n71gpu-test.c` with the NDK; `n71keys.c` and `n71bt.c` were
  only syntax-compiled with the host compiler.
- First Android boot with the GPU path, the GPU probe result, and the CPU
  fallback switch on the phone.
- The GPU test APK on the phone, and SurfaceFlinger/gralloc on either path.
- Installing TalkBack 15.1 and eSpeak NG 1.52 from `/metadata` on Android 17,
  and whether TalkBack 15.1 runs correctly on Android 17.
- Enabling TalkBack by writing secure settings with no screen, disabling the
  lock screen, and waiting for the launcher to be on top.
- The boot cue on the phone: the chime through the Android audio path, the
  eSpeak spoken line, and the media volume change.
- TalkBack speech from the speaker, and volume keys changing its loudness.
- Physical buttons, including long-press Home = recents.
- Wi-Fi, Bluetooth, and the new `n71keys`/`n71bt` services on the phone.
- The 256 MiB partition table and metadata streaming in `install.sh`.
- `sh build.sh` and `sh install.sh` end to end on a Mac.

Touch and key checks in Orchard Linux are optional and can be run before
this milestone goes further.

## Files

- `install.sh` — one-command install (asks for `ERASE`)
- `start.sh` — later Android, Linux, or log starts
- `build.sh` — run steps 2 to 4
- `steps/` — setup, Apple files, build, Android image
- `boot/` — boot arguments, m1n1 patch, payload builder
- `kernel/` — Orchard Linux config, firmware manifest, regulatory db,
  kernel patches
- `gpu/mesa/` — Mesa patch (gralloc fallback linear)
- `android/odm/` — Sightless OS device layer: init rc, scripts, build.prop,
  audio policy, permissions, placeholders for bind-mounted payload files
- `android/native/` — `n71keys.c`, `n71bt.c`, `n71gpu-test.c`
- `android/n71gpu-test/` — GPU test APK source and built APK
- `android/n71bootcue/` — boot cue APK source and built APK (chime + spoken
  line)
- `android/ramdisk/` — first-stage fstab
- `tools/` — helper scripts, including `get-firmware.py`, `z2fw_n71.py`,
  `build-android.sh`, `vm-cpu-payload.sh`, `vm-images.sh`

## Credits and license

Based on the iPhone 8 project `lkjhgcffo/iphone-android` (GPL-2.0).
Boot: [Orchard Linux](https://github.com/OrchardLinux) m1n1 and Linux
kernel, [Hoolock Linux](https://github.com/HoolockLinux) `remote_boot` and
`HoolockRD`, `gaster` for checkm8. Android from
[Google Cuttlefish](https://source.android.com). Mesa from
[OrchardLinux/mesa](https://github.com/OrchardLinux/mesa). The 6s touch
firmware layout follows Orchard's `z2fw` recipe.

The scripts and patches are GPL-2.0; see `LICENSE`. Apple firmware is not
included. TalkBack (Apache-2.0) and eSpeak NG (GPL-3.0-or-later) are fetched
from F-Droid by `tools/get-accessibility.sh`; their APKs are not in this
repository.
