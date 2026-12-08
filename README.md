# Megatouch XL on MiSTer (ao486 + FPU fork)

This branch runs the Merit **Megatouch XL** bar-top games on MiSTer: **XL (1997, R1)**, **XL 6000 (r07)**, **XL Gold (r01)**,
**XL Super 5000 (R5I)** and **XL Titanium**. It is the ao486 core with kblood's x87 FPU, plus the
Megatouch hardware the games expect.

> **No game files are included and none will be provided.** You need your own dumps: the I/O board ROM,
> the DS1205 security key and the game CD or hard disk. Please don't ask for them or link them in issues.
>
> Not affiliated with, endorsed by or connected to AMI Entertainment or Merit Industries.
> "Megatouch" is a trademark of its owner and is used here only to say which games the core runs.

## What was added to ao486
* **Merit I/O board:** ROM disk, the 29F040 flash with its bank switching, and NVRAM. The NVRAM is saved to SD
  as `savestates/AO486/<rom name>_1.ss`.
* **DS1205 "MultiKey" security key:** a model of the key's protocol. The key contents come from your dump,
  loaded with the ROM.
* **CS4231 / Windows Sound System codec** at 0x224 (DMA1, IRQ5). The games need it to start.
* **MicroTouch serial touchscreen on COM1**, including the extended calibration (CX) the games use. The MiSTer
  mouse is the touchscreen, with an optional pointer overlay on HDMI.
* **ET4000 hidden DAC register,** so the BIOS reports 16-bit modes correctly.
* **IDE fixes** for the Mitsumi CD driver, and an option to present the CD as the primary channel.
* **Tablet remote** (optional, off by default): picture, touch and sound in a web browser. See below.
* The x87 FPU from kblood's fork. The CPU runs at 56 MHz, the default.

## Installing
Unzip the release zip to the root of the SD card. It holds the core (`_Unstable/_Core/Megatouch_XL_<date>.rbf`)
and one launcher per game (`_Unstable/Megatouch XL ….mgl`). Nothing needs renaming: the launchers name the core
without its date, and MiSTer picks the newest one, so a new release just replaces the zip's files. The core sits
in `_Core/` because on its own (no ROM) it doesn't boot; start the games from the launchers.

Then add your own game files to `games/AO486/megatouch/` (below).

## Files you need
Build the ROM bundle from your MAME set with `tools/megatouch/make_megatouch_rom.py`, and convert a CHD to .cue/.bin
(2048-byte sectors) with `chdman extractcd`. The launchers expect these names:

| Game | MAME set | ROM bundle | Disc / disk |
|---|---|---|---|
| XL (1997) R1 | mtouchxl | `megatouch_xl1997.rom` | `xl1997_r1.cue` |
| XL Super 5000 R5I | mtchxl5k | `megatouch_super5000.rom` | `super5000_r5i_fixed.cue` (NAME.DAT fixed, see below) |
| XL 6000 r07 | mtchxl6k | `megatouch_xl6000.rom` | `r07_trivia.cue` (TPICS3.LIB added, see below) |
| XL Gold r01 | mtchxlgld | `megatouch_xlgold.rom` | `xlgold_r01.cue` |
| XL Titanium | — | `megatouch_titanium.rom` (`--blank-board`, any set) | `titanium.vhd` (hard disk image) |

```
python3 -I tools/megatouch/make_megatouch_rom.py mtchxl6k.zip megatouch_xl6000.rom
```

Known problems in the dumps:
* **XL 6000 r07:** the CD has no `MISC\TPICS3.LIB`, so Trivia Whiz and Power Quiz drop to DOS (in MAME too).
  The same file from the Super 5000 R5I CD works. `tools/megatouch/iso_add_file.py` adds it to a copy of the image.
* **Super 5000 R5I:** `NAME.DAT` on the CD is missing its first 8 bytes (`Sol\r\nRun`), so attract mode and high
  scores open the wrong files and the game hangs (MAME marks it not working for this reason). Fix the file and
  write it back with `tools/megatouch/iso_replace_file.py`.
* **Titanium (86Box image):** the image is shorter than its own partition. Pad it with zeros to the partition size,
  or the game loses its settings at every boot.
* `tools/megatouch/make_megatouch_save.py` can seed the save file from MAME's NVRAM (XL Gold ships with one).

## Playing
* The mouse is the touchscreen. Coin is the **5** key, Setup is **F2**, and touchscreen calibration is **F3**.
* For free play, use the game's own Setup menu. On the XL 6000 and Gold, also set "Disable free credits" to No,
  or it resets free play at every boot.

## Tablet remote (optional)
Play from a tablet or phone browser: picture, touch, sound, and Coin/Setup/Calibrate buttons. Nothing of it runs
unless you turn it on; the games don't need it.

To use it, run **megatouch_remote_setup** once from the MiSTer's Scripts menu (the release zip puts it there,
with the service in `megatouch_remote/`). It starts the service and adds it to `linux/user-startup.sh`, so it
starts at every boot. Then set **Tablet remote (port 8080) = On** in the core's OSD and open
`http://<mister>:8080/`; the script shows the address. To stop using it, delete the lines between
`megatouch_remote: BEGIN` and `END` in `linux/user-startup.sh`.

How it works: with the OSD option On, the core copies the codec sound, the screen mode and the palette to a
reserved DDR area. The service (`tools/megatouch/remote/`, Python 3, stdlib only) reads them from `/dev/mem`,
serves the page, and sends touches back as mouse moves via uinput. Without the core it only checks for it a few
times a second.

## Credits
* ao486 by Aleksander Osman; MiSTer port by Sorgelig and the MiSTer-devel contributors.
* x87 FPU: kblood (Kasper), https://github.com/kblood/ao486_MiSTer
* The Megatouch hardware models (DS1205, MicroTouch, I/O board) follow the behaviour of MAME's drivers and
  devices (mtouchxl, ds1205, microtouch). Thanks to the MAME team and to the people who dumped these games.

## Licence
As for ao486_MiSTer: `rtl/` is BSD (see LICENSE), and the MiSTer framework in `sys/` is GPL. The new files in
`rtl/soc/merit/` are GPL-3.0-or-later.

---

# ao486 port for MiSTer by Sorgelig.

MiSTer port of the ao486 core originally written by Aleksander Osman, which has been greatly reworked with many new features and performance added.

Original Core [repository](https://github.com/alfikpl/ao486)

## Features:
* 486SX33 performance (no-FPU).
* 256MB RAM
* SVGA with up to 1280x1024@256, 1024x768@64K, 640x480@16M resolutions
* Sound Blaster 16 (DSP v4.05) and Sound Blaster Pro (DSP v3.02) with OPL3 and C/MS
* High speed UART (3Mbps) internet connection
* MIDI port (dumb and fake-smart modes)
* External MIDI device support (MT32-pi and generic MIDI)
* 4 HDDs with up to 137GB each
* 2 CD-ROMs
* Shared folder support

## How to install

* Copy ao486.rbf to the _Computer folder on your SD card.  This will be automatically copied there if you are using the update script.
* Create games/ao486/ directory on SD card and copy [boot0.rom](https://github.com/MiSTer-devel/ao486_MiSTer/blob/master/releases/boot0.rom), [boot1.rom](https://github.com/MiSTer-devel/ao486_MiSTer/blob/master/releases/boot1.rom) there.
* For CD images, the typical location is games/ao486/cd/ and you can either have the game folders, or CHD, IMG, ISO, BIN/CUE files in the root for mounting.  The imgset command can be used in DOS to mount/unmount images placed here by passing the exact path.
* For floppy: copy desired floppy raw image with extension **img** to games/ao486/floppy/ directory.  The imgset command can be used in DOS to mount/unmount images placed here by passing the exact path.
* For HDD: create an empty file of desired size with extension **vhd** in ao486 directory (or prepare .vhd file separately with any tool supporting .vhd or hard disk .img files and copy to games/ao486/ folder)
* Boot ao486 and in OSD choose desired floppy, hdd, cd, and boot order.  A valid DOS or supported OS boot is required for the core to boot an OS.  Typical use cases: DOS Install disks on floppy with a clean VHD mounted for HDD. Pre-configured VHDs with OS and programs, Boot CDs, etc.
* Save settings and press "Reset and apply HDD"
* Optional shared folder can be used in conjuction with [MisterFS.exe](https://github.com/MiSTer-devel/ao486_MiSTer/blob/master/releases/drv/misterfs.exe) running as a TSR in your DOS image to exchange files between games/ao486/shared from inside DOS.

HDD image is a raw image with MBR. It can be opened in Windows/Linux by many applications,
so it's possible to prepare a HDD in windows/linux (in most cases you need to work with .img files, then just rename it to .vhd extension)

### Core Speed and Options and Drivers
The default core speed is set to 90Mhz with both L1 and L2 caches enabled.  This will give you the maximum speed for the release version of ao486.  Some games, especially older games, are sensitive to speed and cache so you can change the speed options and cache to fit the game.
Optionally you can use the sysctl.exe program to automatically change these settings before launching your game.  This is especially useful for batch scripts where you want to change those options and then set it back after the game exits.

Core options under Hardware:
* CPU Clock: 15MHz, 30Mhz, 56MHz, 90Mhz (90MHz)
* L1 Cache: On, Off (On)
* L2 Cache: On, Off (On)
* RAM Size: 256MB, 16MB (256MB)

Optional programs and drivers:  https://github.com/MiSTer-devel/ao486_MiSTer/tree/master/releases/drv
* MISTERFB.DRV/INF: Windows Video Driver
* imgset.exe: Used for mounting fdd, cd, and ide drives. Run 'imgset' for options.
* misterfs.exe:  You will need to copy this file to a VHD and run it using, "misterfs LETTER" where letter is the drive letter you want to mount the shared folder to.  Create a /games/ao486/shared folder and copy files named to the 8.3 filename standard (SFN - short filename). This allows for file copy from the shared folder and accessable from within dos on a mounted drive.  The tool is basic so it should be mainly used for file copy and not for running programs.
* modem9x.inf: Used for Windows modem setup.
* mpuctl.exe: tool for sending commands to the optional mt32-pi baremetal synth.  See reference below.
* sbctl.exe: set Sound Blaster configs.  Supported: I5,I7,I10,H5,H1,T4,T6
* sysctl.exe: Used for setting core options and cache referenced above from command line. Usase: SYSCTL SYS/MENU 90Mhz/56Mhz/15Mhz L1+/L1- L2+/L2-

### Gravis UltraSound
Default config: baseport=240, IRQ1=7, IRQ2=7, DMA1=7, DMA2=7. (SET ULTRASND=240,7,7,7,7)
If you changed(sbctl.exe tool) SB IRQ to 7, GUS IRQ1&2 changed to 5.
Supported GUS 1MB DRAM(required SDRAM module). Any CPU frequency, except 15MHz(too slow).

### Sound Blaster
Default config: A220 I5 D1 H5 T6
Supported alternative configs with IRQ 7 or 10 and/or no-HDMA (16bit DMA through 8bit DMA).
Standard SB16 config (diagnose) can be used to set alternative settings, or included sbctl util. Windows driver manages alternative settings by itself when manually configured.

Current implementation supports SoundBlaster Pro specific commands (not available in SB16 originally) as well. Compatible config for SBPro is "A220 I5 D1 T4" in case if some game will require it.

ASP/CSP is not implemented, but some specific commands with dummy replies are added to let Windows driver work.

Simple volume (only master volume) is implemented in mixer so windows volume can be used in additional to standard MiSTer volume control.

### C/MS Audio
C/MS (dual SAA1099) can be enabled in OSD. When enabled it prevents OPL2/3 access on ports 220-223. OPL2/3 still can be accessed on ports 388-38B (AdLib).

### OPL2/3 (Adlib)
OPL2/3 can be accessed as a part of Sound Blaster board at ports 220-223 (if C/MS is not enabled) and 228-229(OPL2 only). However it's recommended to use AdLib ports 388-38B instead.

### MIDI settings:
* address: 330h
* IRQ: 9

### MT32-pi support:
[MT32-pi](https://github.com/dwhinham/mt32-pi) connection is supported through USER I/O port. MT32-pi is automatically detected.
Supported straight and crossed RX<->TX cables.

MT32-pi config and settings are [here](https://github.com/dwhinham/mt32-pi/wiki/MiSTer-FPGA-user-port-connection).

MT32-pi interface board is on [Hardware repository](https://github.com/MiSTer-devel/Hardware_MiSTer)

LCD and buttons are for convenience but not required. Basically only USER I/O connector is required, so it can be assembled without interface board.

### Note:
* Press **WIN+F12** to access **OSD on ao486 core**. F12 alone acts as generic F12 PC key.

### CD-ROM
Currently only data portion of CD is supported. Best image format is ISO, but BIN/CUE and CHD format discs still can be mounted. You just need to mount bin file or if it's multi-file image, then usually first track is data which you need to mount.

IDE 1-0 has special function - it's a placeholder for CD. So you can hot-swap CD images in this drive. Regardless special function this drive also supports HDD images. Once HDD image is loaded upon reboot this drive loses CD placeholder feature.

### Hard Disk and CD-ROM in Windows
Core supports up to 4 HDD images up to 137GB each. Up to 2 CD-ROMs are supported.

Currently due to unknown source of issue Windows works with IDE devices through BIOS. Most likely some BIOS function doesn't supply correct info for Windows drivers.
It doesn't prevent windows from working but you need to keep in mind some specifics:
* Hard disks mounted on Primary IDE (0-0/0-1) need no attentions. They simply work.
* Driver for Secondary IDE (1-0/1-1) have yellow mark. It's recommended to delete this device from device list - it's not used anyway but will be installed every time you start automatic HW detection procedure.
* CD-ROM needs oakcdrom.sys and mscdex.exe added to config.sys and autoexec.bat respectively (you may find them on bootable Window98 CD). Windows will use it to access CD-ROM.
* CD-ROM autostart won't be automatically triggered (because work through BIOS). After replacing image file in CD-ROM you need to refresh the folder with drives (F5) and icon of CD will be changed if provided by image. Autostart will be triggered when you click on CD icon.

### Building core
* Quartus 17.0 doesn't install properly on newer Linux distros, so use Docker instead. Install Docker for your dist https://docs.docker.com/engine/install/
* Download Docker image containing Quartus Lite Edition 17.0 from https://github.com/raetro/sdk-docker-fpga:

        docker pull ghcr.io/raetro/quartus:mister

* Build project
    * After cloning this repo and changing to the directory:

            docker run -it --rm -v $(pwd):/build raetro/quartus:mister quartus_sh --flow compile ao486.qpf

* Access GUI

        docker run --rm -ti --net=host --ipc=host -e DISPLAY=$DISPLAY -v /tmp/.X11-unix:/tmp/.X11-unix --env="QT_X11_NO_MITSHM=1" -v $(pwd):/build raetro/quartus:mister quartus
