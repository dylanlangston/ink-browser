# Running in the QEMU emulator

Live network testing uses the `x4pro-emu` fork of the Xteink X4 Pro emulator
(`dylanlangston/x4pro-em` branch `x4pro-net`) and a network-patched copy of
your own XTOS Licorice 26121904 flash dump. Never commit flash dumps, card
images or credentials.

```sh
# 1. Build the package
cd /home/dylan/Source/inkbrowser
make package

# 2. Build an SD card image with the app installed in /XTApps/inkbrowser
export PATH="<mtools>/bin:/usr/sbin:/sbin:$PATH"
mkdir -p /tmp/card/XTApps/inkbrowser /tmp/card/AppFiles/inkbrowser
cp dist/inkbrowser.xtapp /tmp/card/XTApps/inkbrowser/app.xtapp
<emu>/tools/mksd.py /tmp/sd-inkbrowser.img --size 64M --src /tmp/card --force

# 3. Patch a scratch copy of the flash with the network agent
export X4EMU_XTENSA_GCC=/path/to/xtensa-esp32s3-elf-gcc
<emu>/tools/netpatch.py images/device/flash.bin -o /tmp/flash-net.bin

# 4. Boot, open drawer -> InkApp -> Ink Browser
cd <emu>
.venv/bin/python tools/x4emu --name inkbrowser run \
  --flash /tmp/flash-net.bin --sd /tmp/sd-inkbrowser.img \
  --net --boot-hold-power --icount shift=2,sleep=off --fast-epd \
  -- -L <emu>/qemu/pc-bios
```

Tap sequence for the emulator (landscape CLI coordinates map to portrait via
`to_gt911`): hamburger `(94, 33)`, InkApp row `(315, 149)`, first card
`(185, 385)`. After that, tap targets can be derived from a rotated-up
screenshot with CLI `(x, y) = (portrait_y, 479 - portrait_x)`.

`x4emu screenshot` returns an 800×480 landscape PNG; rotate it `-90°` (PIL
`rotate(-90, expand=True)`) to read portrait text.

## Verified live run

On the Licorice 26121904 emulator with the network agent:

- `https://m.wikipedia.com/` redirected to `https://m.wikipedia.org/` and then
  `https://www.wikipedia.org/`; the portal rendered with its logo, top-ten
  language links, centered layout, search label/field and the host dark theme.
- The new minimal top bar (back/forward chevrons, URL pill with in-pill reload,
  menu dots) rendered on the device.
- The portal's external JavaScript files were downloaded via the saved-file
  path; modern bundle syntax failed to compile and was logged/skipped, and the
  page still rendered. The JavaScript subset, DOM bridge, timers, external
  scripts, single-step mode and Acid3 (60/100) are covered by the host-stub UI
  and Lua tests.

The host's `ctx.input:text` keyboard has not been exercised through QEMU yet;
address/form editing is covered by the host-stub UI suite.

## Browser emulator / site

The OPDS Browser project also has an in-browser TypeScript emulator and GitHub
Pages site. Ink Browser has not been ported to that site yet; `tools/harness.py`
is the fast local host-stub target.
