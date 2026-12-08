# SegPad: NIfTI segmentation on iPad

SegPad is a small native iPadOS app (SwiftUI + Metal) for one job: open a NIfTI
image, segment it with Apple Pencil, and save the segmentation as NIfTI on the
same voxel grid. It takes its workflow cues from 3D Slicer's Segment Editor but
is a separate, iPad-first app. It does not use any Slicer code or assets.

## Build and run

The app is a Swift app package (`SegPad.swiftpm`), so there is no `.xcodeproj`.

- **Mac + Xcode 16 or later:** open the `iPad/SegPad.swiftpm` folder in Xcode,
  choose your iPad (or an iPad simulator) as the run destination, set your team
  under *Signing & Capabilities*, then Run. Use the Release configuration
  (*Product › Scheme › Edit Scheme › Run › Build Configuration*) for the best
  editing speed on large volumes.
- **Directly on the iPad:** copy `SegPad.swiftpm` to the iPad (for example via
  iCloud Drive) and open it in the Swift Playgrounds app, then tap Run.

Requires iPadOS 18 or later. Designed for iPad Pro (M1) with Apple Pencil 2,
and also runs on older iPads with iPadOS 18 (for example iPad 8th generation,
A12, 3 GB RAM, Apple Pencil 1st generation).

### Older iPads (3 GB RAM)

- The app checks free memory before opening an image and explains when an
  image is too large instead of being closed by iPadOS. Roughly, a 3 GB iPad
  handles a 512×512×300 CT comfortably; crop or downsample bigger images.
- Undo history is capped to about 8% of the device's RAM.
- Apple Pencil 1st generation has no double tap or hover: use the Erase tool
  button instead of double tap. Without a Pencil, turn on *Settings › Finger
  draws*.

### Installing on an iPad over USB (Mac)

1. On the iPad: *Settings › Privacy & Security › Developer Mode* → on (the
   iPad restarts). This entry appears after the iPad has been connected to
   Xcode once.
2. Connect the iPad by USB, unlock it and tap *Trust*.
3. Open `iPad/SegPad.swiftpm` in Xcode, select the iPad as the run
   destination, pick your team in *Signing & Capabilities* (a free Apple ID
   works; the app then has to be re-installed every 7 days), and Run.
4. First launch only: on the iPad, *Settings › General › VPN & Device
   Management* → trust your developer certificate.

Without a Mac, open `SegPad.swiftpm` in Swift Playgrounds on the iPad instead.

## Workflow

1. **Open Image…** and pick a `.nii` / `.nii.gz` file in Files. Select the
   image *and* its segmentation together to open both in one step (the file
   whose name contains `seg`, `label` or `mask`, or else the smaller file, is
   treated as the segmentation). Recently opened pairs are one tap away on the
   start screen.
2. Pick a segment (or tap **Add**), pick a tool, and draw with the Pencil.
3. Tap **Save** (✓). If the segmentation came from a file, it is overwritten in
   place; otherwise you choose where to save it (`<image>_seg.nii.gz`).

## Correcting many cases

Put the data in the app's own folder, *On My iPad › SegPad* (with the iPad
plugged into a Mac: Finder › the iPad › *Files* tab › drag onto SegPad):

```
images/<case>_0000.nii.gz   image (nnU-Net names are matched; plain <case>.nii.gz works too)
pred/<case>.nii.gz          prediction to correct (optional)
corrected/<case>.nii.gz     written by SegPad
```

The app then opens on a **Cases** page: tap a case (or *Next to correct*),
fix the segmentation, and tap **Save & Next**. Saving writes
`corrected/<case>.nii.gz` (the prediction is never overwritten), and a corrected
case reopens from its saved version. Ticks show which cases are done.

## Gestures

| Input | Action |
| --- | --- |
| Apple Pencil | Uses the current tool. Pressure sets brush size (can be turned off). |
| Pencil double tap | Toggle eraser / previous tool |
| One finger, drag up/down | Scroll slices |
| Touch and hold, then drag | Window/level (horizontal = width, vertical = level) |
| Two fingers | Pinch to zoom, drag to pan |
| Tap | Move the crosshair; the other views jump to that point |
| Double tap | Maximise this view / restore the layout |
| Slider at the bottom of a view | Jump anywhere in the stack |
| View name (top-left) | Make that view the large one |

No Pencil? Turn on **Settings › Finger draws**; then one finger draws, two
fingers zoom and pan, and large ▲/▼ buttons on each view step through slices
(hold to keep moving). The bottom slider still jumps anywhere.

The app has its own *On My iPad › SegPad* folder: with the iPad plugged into
a Mac, drag NIfTI files onto SegPad in Finder's *Files* tab for the iPad.

Magic Keyboard: ↑/↓ slices, ⌘Z / ⇧⌘Z undo/redo, ⌘S save, ⇧⌘S save as,
⌘O open, ⌘1–⌘5 tools, Tab next segment.

## Tools

- **Paint**: circular brush (size in mm), optional 3D sphere brush.
- **Draw**: trace an outline; lifting the Pencil fills it.
- **Erase**: removes the selected segment only.
- **Fill**: tap to fill the connected region with similar intensity (2D or 3D).
- **Threshold**: live preview of an intensity range; *Apply to volume* sets the
  segment to that range, and the Pencil paints only inside the range.
- **Masking**: overwrite other segments on/off; restrict any tool to the
  threshold range.
- **Clean up**: keep largest island, clear segment.
- Unlimited undo/redo (bounded at ~300 MB of history).

## Views and contrast

- Axial, sagittal and coronal views; layouts *1 + 2*, *3 side by side*, or
  *single*. Radiological display convention (patient right on screen left),
  oriented from the NIfTI sform/qform like Slicer does for the nearest
  anatomical planes.
- Window/level defaults to a robust automatic range; CT images get presets
  (soft tissue, abdomen, liver, brain, lung, bone).
- Segment fill opacity and outlines, smooth or nearest-neighbour image display.

## Files

- Reads NIfTI-1 and NIfTI-2, `.nii` and `.nii.gz`, any scalar data type, either
  byte order, applying `scl_slope`/`scl_inter`. For 4D images the first volume is
  used.
- Segmentations must be on the same voxel grid as the image. Label values are
  kept: a file with labels 1, 2, 7 is saved back with 1, 2, 7. Up to 255
  segments.
- Saved segmentations are NIfTI-1 with the image's dimensions, pixdim,
  qform and sform copied exactly, stored as uint8 (int16/int32 only when label
  values need it).

## Code map

- `Sources/Model`: NIfTI + gzip I/O, volume, slice geometry, editing algorithms.
- `Sources/Render`: Metal renderer (shared 3D textures, the shader samples the
  slice directly, so scrolling uploads nothing) and the touch/Pencil view.
- `Sources/UI`: app state and SwiftUI screens.

## Not yet included

Fill between slices (interpolation), smoothing, islands by size, 3D surface
view, DICOM, oblique reslicing.
