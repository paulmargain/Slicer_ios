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
  button instead of double tap. Editing always needs the Pencil; fingers only
  navigate.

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
images/<series>_0000.nii.gz   image (nnU-Net names are matched; plain <series>.nii.gz works too)
pred/<series>.nii.gz          prediction to correct (optional; subfolders such as KL_0/ are fine)
pred_v2/<series>.nii.gz       newer prediction (optional; pred_v3/ and so on work too)
labels.json                   segment names (optional; an nnU-Net dataset.json works)
corrected/<series>.nii.gz     written by SegPad: the full label map
corrected/<series>.json       written by SegPad: which slices were validated
corrected/<case>.case.json    written by SegPad when the case is finished
```

Series of the same case are grouped by the part of the name before the plane
word: `MB00030_V7_L_20160809_Water_Axial_FSEfw_s4`,
`..._Water_Coronal_...` and `..._Water_Sagittal_...` form case
`MB00030_V7_L_20160809`. A case opens with its sagittal series in the large
view (on top in portrait, on the left in landscape) and the axial and coronal
series in the small ones, each in the plane it was acquired in and with its own
prediction and contrast.

When the predictions are in subfolders of `pred/` (such as `KL_0/` … `KL_4/`),
the case list is sorted into them. Pick a folder at the top of the list and
*Next case* stays inside it. Cases without a folder come last.

A series that has a newer prediction (`pred_v2/`, `pred_v3/`, …) opens on the
newest one. **v1 | v2** at the top of its view (or V, for the large view) shows
the earlier ones for checking, view only. A series corrected on an earlier
version keeps its validated and edited slices; its other slices come from the
newest. `base` in `corrected/<series>.json` says which prediction the untouched
slices come from (none = v1).

Correcting only some slices:

1. Scroll to a slice in any of the three views and fix it with the Pencil.
2. Tap **Validate** on that view. The slice is marked (green frame, green tick
   on the slider) and the series is saved at once: the label map to
   `corrected/<series>.nii.gz` and the validated slice list to
   `corrected/<series>.json` (0-based voxel indices along `sliceAxis` of the
   NIfTI file). Tap again to remove the mark.
3. Repeat in any view, in any order. Edited but not validated slices show an
   orange tick.
4. Tap **Next case** when you want to move on: everything is saved and the
   case is marked done. **Cases** (top left) also saves before going back.

A case reopens from its saved files, with its validated slices marked.
Finger tap on a view links the views: the other two jump to the slice through
that point, and dashed lines show where the other views' slices cut this one.

## SegPad Review

`SegPadReview.swiftpm` is a separate copy of the app (bundle id
`org.segpad.SegPadReview`, own *On My iPad › SegPad Review* folder) to correct
knees with a doubtful cartilage thickness map. The map of the mask is shown next
to the map of another visit and is computed again on the iPad after every edit.

```
images/<series>_0000.nii.gz      sagittal image, slices along k
pred/, pred_v2/                  model mask, automatically corrected mask (edited)
cth/cthmap.bin                   vertices → 202 x 80 map, the same for every knee
cth/<series>/geometry.bin        reference knee registered to this knee
cth/<series>/visits/*.npy        maps of the other visits
cth/<series>/info.json           slices changed automatically, slices without fat suppression
corrected/                       mask, validated slices and <series>_CTh_map.npy
```

The white line on the maps is the current MRI slice. Touching a map moves the MRI
to that point. *Difference* shows this mask minus the other map (red = thinner).
*Unusable* tags an image that is too bad to segment (`"unusable": true` in
`corrected/<series>.json`); the case then counts as done and must be left out of
training. Subfolders of `pred/` (such as `pred/1_Large_gaps/`) group the case list.
The registration is not repeated on the iPad: it only needs the bones to stay
roughly where they are. The thickness is measured between the 3 mm slices by
shape interpolation, not with the upsampling network used on the cluster, so the
map is close to the cluster map (r about 0.95) but on average 0.1 mm thinner.

## SegPad Dixon

`SegPadDixon.swiftpm` is a separate copy of the app (bundle id
`org.segpad.SegPadDixon`, own icon and own *On My iPad › SegPad Dixon* folder),
so it installs next to SegPad without touching it. It has the same tools, but
only the 3-point Dixon is segmented and validated, always in the sagittal
plane. The other axial, coronal and sagittal series of the same knee open next
to it as view-only references, linked to the same position.

```
images/<case>_3_POINT_DIXON_0000.nii.gz   Dixon image to segment
pred/<case>_3_POINT_DIXON.nii.gz          prediction (subfolders such as KL_0/ are fine)
pred_v2/, pred_v3/, ...                   newer predictions, same file names (optional)
context/<case>_AXIAL_PD_FAT_SAT.nii.gz    references: any file with the same case name
context/<case>_SAG_PD_FAT_SAT.nii.gz      and a plane word (axial, sag, cor)
context/<case>_HR_COR_STIR.nii.gz
corrected/                                written by the app, Dixon only
```

The slider at the bottom of the Dixon view fades it into the other sagittal
series, resampled to the same patient position (like the foreground/background
slider in Slicer). Tap a name, or press B, to switch at once. Segments stay on
top, edits always go to the Dixon grid, and touch-and-hold contrast acts on
the image that dominates.

With `pred_v2/`, `pred_v3/` and so on, every case opens on the newest version.
**v1 | v2 | v3** at the top of the Dixon view (or V) shows the earlier ones for
checking, view only. A knee corrected on an earlier version keeps its validated
and edited slices; its other slices come from the newest. `base` in `corrected/<series>.json` says which prediction the
untouched slices come from (none = v1).

**Lock** next to *Validate* (or L) keeps the Dixon on its slice: scrolling, the
slice bar, linked taps and undo cannot move it until it is unlocked.

The case list is sorted into the subfolders of `pred/` (`KL_0/` … `KL_4/`,
`KL_unknown/`); cases without a KL folder come last. Pick a folder at the top
of the list and *Next case* stays inside it.

`<case>` is for example `MB00065_V0_R`. Build it with the `SegPadDixon` scheme.

## Gestures

| Input | Action |
| --- | --- |
| Apple Pencil | Uses the current tool. Pressure sets brush size (can be turned off). |
| Pencil double tap | Toggle eraser / previous tool |
| One finger, drag up/down | Scroll slices |
| Touch and hold, then drag | Window/level (horizontal = width, vertical = level) |
| Two fingers | Pinch to zoom, drag to pan |
| Tap | Link the views: the others jump to the slice through that point |
| Double tap | Maximise this view / restore the layout |
| Slider at the bottom of a view | Jump anywhere in the stack |
| View name (top-left) | Menu: make it the large view, contrast, jump between validated slices |
| **Validate** (top-right of a view) | Mark the slice you see as checked and save |

Fingers never edit: only the Pencil draws.

The app has its own *On My iPad › SegPad* folder: with the iPad plugged into
a Mac, drag NIfTI files onto SegPad in Finder's *Files* tab for the iPad.

Magic Keyboard (acts on the large view): ↑/↓ slices, ⌘↩ validate, ⌘Z / ⇧⌘Z
undo/redo, ⌘S save, ⌘1–⌘4 tools, Tab next segment.

## Tools

Every tool works on the slice you see, so validated slices stay independent.

- **Paint**: circular brush (size in mm).
- **Draw**: trace an outline; lifting the Pencil fills it.
- **Erase**: removes the selected segment only.
- **Fill**: tap to fill the connected region with similar intensity.
- **Overwrite other segments** on/off.
- Undo/redo across the three views (bounded at ~300 MB of history).

## Views and contrast

- One view per series, in its acquisition plane (the plane across its thickest
  voxel axis); layouts *1 large + 2 small*, *all side by side*, or *single*.
  Radiological display convention (patient right on screen left), oriented from
  the NIfTI sform/qform like Slicer does for the nearest anatomical planes.
- Window/level per view, defaulting to a robust automatic range.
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
