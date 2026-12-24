# Build the glasses

Two cameras look at your eyes. A third sees the screen and the objects you pick up. One powered USB hub carries all three feeds to your Mac.

Start with the [parts layout](guide/parts.png). If an agent is helping, have it read the [glasses skill](../.agents/skills/frisco-glasses/SKILL.md). Give it your country and a photo of anything you already own.

## Shopping list

| Qty | Part | What must match |
|---:|---|---|
| 2 | [Eye cameras](https://evalm.com/products/20624316?variant=46327332208869) | **50° colour, 30 FPS**, adjustable focus at eye distance, passive ambient light only, no illuminators |
| 1 | [Scene camera](https://evalm.com/products/20624316) | **80° colour, 30 FPS**, passive ambient light only, no illuminators |
| 3 | Camera leads | Board connector and pinout matched to the supplied module, USB-A data plug at the hub. Check what's in the box first. |
| 1 | [Powered four-port USB hub](https://www.infinitecables.com/products/4-port-usb-2-0-hub-white) | Upstream data cable and matching wall supply. Add a USB-C data adapter if needed. |
| 1 | [Binocular frame plate](binocular-frame.stl) | All 21 printed pieces. See print settings below. |
| 6 + 6 | M2 × 10 mm machine screws and M2 hex nuts | Two pairs per camera. Buy spares. |
| 6 + 3 | M3 × 12 mm and M3 × 16 mm machine screws | Standard 0.5 mm pitch |
| 7 | M3 hex nuts | Fit into the printed knobs. Buy a few spares. |
| 1 set | Small drivers, metric hex keys, removable cable ties | Match fastener heads. Add three USB extension leads if necessary. |

Use the HBVCAM-1914S V44 board format, 25 × 12 mm, USB video at 640 × 480 with MJPEG. **Check the actual variant before ordering.** One listing can contain different boards, optics and lighting options. Ask for a picture of the exact board, mounting dimensions, a matching cable and confirmation of passive colour operation. Check the two diagonal holes against the print. A matching sensor name alone tells you very little about fit.

## Print once

Send [binocular-frame.stl](binocular-frame.stl) to a local print shop or slice it yourself. Choose millimetres, 100% scale, black PLA, 0.20 mm layers and 50% infill. The whole plate measures approximately 236.8 × 181.1 × 33.1 mm. A smaller printer can split the objects and rearrange them without rescaling. Ask the shop to keep every loose piece.

![Frame and 21 parts grouped by shape](guide/parts.png)

## Identify the cameras before mounting

1. Run `./setup` at the repo root. Connect power and the hub to your Mac. Run `xcrun swift scripts/cameras.swift` once to see which devices were already present.
2. Plug in one board at a time. Run the same command after each connection. Label each new ID and lead. Use hub ports 4 and 3 for the two 50° cameras and port 2 for the 80° camera. Keep the same connections after setup.
3. If the reported assignments differ, quit Frisco and run `xcrun swift scripts/cameras.swift assign EYE1_ID EYE2_ID SCENE_ID` with the three actual IDs in that order. Never guess the outward camera. Run the listing again and check all three assignments.
4. Open Frisco, click the eye and grant camera access. Cover each lens in turn to check its preview. **Scene 3 must show the world.** With the boards on the desk, check the two close lenses on printed text at their intended working distance and the scene lens on the monitor. For an inverted image, quit Frisco, run e.g. `xcrun swift scripts/cameras.swift rotate 1 180` and reopen. Use 0 to undo a half-turn.
5. Unplug the boards before mounting. Work over a tray. Test every joint before tightening.

## Assemble

The colours in the drawings identify parts. All the printed pieces can be black. Each numbered link opens a full-size diagram.

1. [Nose support](guide/step1.png) — Slide the centre tab into the frame. Press an M3 nut flat into the knob and fit one 16 mm screw from the wearer side. Leave the height adjustable.
2. [Side arms](guide/step2.png) — Use two 16 mm screws and two loaded knobs. The rounded ends point back to your ears. The small brackets sit outside, with the wings **forward and up**.
3. [Ear supports](guide/step3.png) — Slide each hook onto an arm, curve down. Use two 12 mm screws with loaded knobs. Start with both sides equally long.
4. [Camera arms](guide/step4.png) — Fit each rail through its rectangular channel. The ball sockets sit low and forward. Use two 12 mm screws with loaded knobs. Check the last two 12 mm screws against the socket clamps, then remove them.
5. [Holders](guide/step5.png) — Set aside the mirrored spare. Pick the two identical holders. Turn one 180° in the plane of the table so the two lens openings face the nose. Dry-fit each unplugged board with both screws before seating either ball. Hold the balls toward you. From the wearer side the small holes should run upper left to lower right. Place each board on the ball side, connector toward the ball. Both screws should slide in together without bending the board. Remove the boards and seat the balls with the clamp screws out. Support the socket at its base. Stop if the plastic starts to split. Reinstall the clamp screws after seating the balls.
6. **Eye cameras.** Face both lenses toward the wearer. Pass two M2 screws through each board's mounting holes and holder, then secure with nuts. Keep connectors, lenses and components clear. Stop if the board bows or either hole fails to line up.
7. **Scene camera.** Fit the 80° board directly to the centre plate above the nose, lens facing out. Use the remaining two M2 pairs. Check that fasteners clear the nose adjustment.
8. **Leads.** Support each socket while inserting its matching plug. Leave slack at every joint, route leads along the outside of the arms and anchor the bundle to clothing. Keep pressure off the connectors. Recheck camera labels before reconnecting. Repeat the lens-cover check after assembly and before cloud scanning. Covering the outward lens should darken only Scene 3.

## Calibrate

Open Frisco fullscreen on the display you'll use. Click the eye. Centre both eyes in their previews and get the monitor edges into Scene 3. Tap Space to start. At each of nine dots, look at the dot, tap Space and hold until it moves. The setup markers disappear when tracking begins.

Look between two controls. The copper outline should follow without clicking. Press ⌥⌘G for a centre check and ⇧⌥⌘G to restore the original fit. Recalibrate after changing displays or moving the frame. If a feed goes missing, close other camera apps and check the assignments and cables before changing software.

## Design credit

Adapted from the [MEYELens hardware](https://github.com/raffaelemazziotti/MEYElens/tree/main/3d_print_files) under [CERN-OHL-P-2.0](LICENSE-HARDWARE). The Frisco plate prepared on December 7, 2026 adds mirrored parts for the second eye, an extra holder and adjustment knobs. Keep this notice with the plate and make it available to anyone receiving the printed parts.
