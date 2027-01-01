# AnySeg for IsiX and OsiriX MD

**Research and education only. Do not use for diagnosis or patient care.**
**Uso exclusivo em pesquisa e educação. Não use para diagnóstico ou atendimento a pacientes.**

AnySeg runs MedSAM2 locally in Swift with MLX and Metal on Apple silicon.
The plugin needs no Python runtime. Inference requires native Apple silicon
and macOS 15 or later. Each viewer has its own plugin bundle.

## OsiriX MD

The OsiriX target uses the OsiriX MD 14.3.1 SDK and sets 14.3.1 as the
minimum host version. Open `AnySeg.osirixplugin` with OsiriX MD and follow
the installation prompts. Restart OsiriX after an update. In version 1.1.2,
the first 2D viewer adds the **AnySeg** button next to the mouse tools.
Open a grayscale series, select the image pane and click **AnySeg**. The
same command is available under ROI tools in the Plugins menu.

If you remove the button, the plugin preserves that choice. To restore it,
choose **Customize Toolbar…** in the 2D viewer and drag **AnySeg** into
the toolbar. The database and 3D windows use separate toolbars.

The preview follows the selected pane. Changing series, pane or phase ends
the session. **Apply** creates editable OsiriX brush ROIs and requests a
single ROI undo snapshot. The volume shown during review is calculated
from the masks before insertion. Recheck it after editing the ROIs.

## Segment a structure

1. Adjust the window and level on a grayscale slice where the target is clear.
   Choose **AnySeg** and accept the research and education notice.
2. Click inside the target. For a small structure inside a larger one, paint
   across its interior, stopping just inside both edges. The stroke estimates
   the size of the target and supplies a box and foreground points to the model.
3. Check the preview. Paint more to include an area or hold **Option** and
   paint to exclude it. Use **Next mask** when several candidates are available.
   **Reset** clears the preview.
4. Choose **Apply** for this slice alone. To follow the target, select a limit
   per direction and choose **Propagate**. The model starts from the selected
   mask in each direction and stays in the same phase. Scroll to inspect each
   slice after tracking finishes. The preview shows the volume in cm³ between
   the first and last segmented slices. It integrates the painted pixel areas
   using the actual distance between adjacent planes. A single slice or
   unusable geometry gives no volume.
5. **Apply** inserts the editable mask ROIs together. **Escape** or **Cancel**
   discards the preview without adding ROIs.

A stroke guides the model. It does not trace an exact contour. Tracking stops
independently on either side when the target disappears, overlap falls too low
or area changes abruptly. It can stop early or follow a different structure.
Review every result. Changing slice before volume review cancels the session.

## IsiX

The 1.1.1 catalog release requires IsiX 6.1.7 or later. The command is
available in the ROI tools menu with IsiXPluginKit API 1.
Hosts that support planar toolbar commands also offer the **AnySeg** button.
On a customized toolbar, use Customize Toolbar to add it. Use the Plugin Manager
in the GitHub edition. The App Store build can include the same plugin at build time.
The universal store bundle displays a compatibility notice on Intel or under
Rosetta. Undo of the entire insertion requires batch ROI undo support and
undo enabled. Viewers with support for AnySeg structure labels recalculate
the volume after edits. Earlier viewers show each slice's area after insertion.

## Model and privacy

The plugin asks for confirmation once per session. After confirmation the first
point downloads [MedSAM2_latest.safetensors](https://huggingface.co/MedMLX/medsam2-mlx/tree/e41ebc8914094fee09f147acc8f86b37d4661497)
from Hugging Face. Only the model request goes out. The plugin sends no images,
patient metadata, coordinates or masks. The cache is in the host's Application
Support directory under `IsiX/AnySeg` or `OsiriX/AnySeg`. Delete the corresponding
directory to remove the model.
The file must be 155906305 bytes and have SHA-256
`6064a53ce41cbb6ede8affb1e1071d9bc961992fa5031fa2d85a649f5fae10d7`.

The [original model terms](https://huggingface.co/wanglab/MedSAM2) apply
separately to the weights, which are excluded from source and release archives.
MedMLX converted WangLab’s original weights to MLX safetensors without retraining.
The plugin includes the [full weights notice](MedSAM2-Weights-NOTICE.txt)
alongside the [code credits](NOTICE) and the plugin’s [LGPL-3.0-only license](LICENSE).

## Build

Use Xcode with Swift 6.3 or later, the Metal toolchain and Python 3.
The default local signature is ad hoc. Use `--sign` with a signing identity
when preparing a signed build.

### OsiriX MD

```sh
python3 script/build.py --host osirix
```

This builds `build/Products/AnySeg.osirixplugin` for arm64. It reads
`OsiriXAPI.framework` from `/Applications/OsiriX MD.app/Contents/Frameworks`.
For another installation, pass that Frameworks folder with `--sdk`.
When the host executable is present, the build also verifies its exported
symbols. The bundle contains neither the SDK nor IsiXPluginKit.
See the [OsiriX plugin development guide](https://www.osirix-viewer.com/resources/osirix-plugin-development-guide/)
for the SDK and host loading conventions.

### IsiX

Use the [IsiXPluginKit SDK](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/tag/v6.1.7).
Pass the directory containing `IsiXPluginKit.framework`.

```sh
python3 script/build.py --sdk /path/to/IsiXPluginKit-SDK-6.1.7 --arch arm64
```

The output is `build/Products/AnySeg.isixplugin`. Use `--arch universal` for a
store build.

### Shared engine

The Swift package exposes `AnySegEngine` separately from the plugin.
A caller supplies a `PlanarImage`
with row-major scalar values, pixel coordinates, level and window width, the
Metal library URL and the verified checkpoint URL. Use `preview` with a
`BrushPrompt` to get candidates and `propagate` with a selected candidate
and an asynchronous slice provider to track a volume. These methods return
cropped masks in source coordinates. The single-point `segment` method
returns a full-size row-major mask of 0 and 255. The build keeps FP32
matrix products local to this plugin.

## Focused checks

On Apple silicon, `./script/build_and_run.sh --verify` builds the OsiriX
bundle, checks volume calculation, and loads the plugin in an isolated AppKit
test process with a synthetic viewer. The checks cover the toolbar icon,
initial placement and manual removal. Set `OSIRIX_SDK` for a nonstandard SDK
folder. Set `ANYSEG_WEIGHTS` to the absolute path of a verified local checkpoint
to exercise point segmentation, propagation, cancellation on pixel changes,
and ROI insertion. The script does not install plugins or restart OsiriX.

The volume calculation also runs without a model or either viewer SDK.

```sh
mkdir -p build
xcrun swiftc -parse-as-library -swift-version 6 \
  Plugin/Sources/MaskVolume.swift Plugin/Tests/MaskVolumeTests.swift -o build/check-volume
build/check-volume
```

For the optional inference comparison, use a Python 3.13 environment with NumPy and
[medsam2-mlx at ed01e5c](https://github.com/MedMLX/medsam2-mlx/tree/ed01e5cd53e74c15e6ed3b5148fe27612ac3e528).
After building, put a verified copy of the weights in `build/reference/` and run
the commands below from the repository root. The comparison uses synthetic
pixels. It checks one point and a 19-slice volume with a foreground stroke
and an exclusion, including memory rollover on both sides of the seed.
Anatomical accuracy requires separate evaluation.

```sh
# Use AnySeg.isixplugin here if you built the IsiX target.
cp build/Products/AnySeg.osirixplugin/Contents/Resources/mlx.metallib build/reference/
python3 script/reference.py build/reference/MedSAM2_latest.safetensors build/reference/reference.mask
xcodebuild -scheme IsiXAnySeg -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/engine/DerivedData 'EXCLUDED_SOURCE_FILE_NAMES=*_nax.cpp' \
  'OTHER_CPLUSPLUSFLAGS=$(inherited) -DMLX_METAL_NO_NAX=1' \
  -only-testing:AnySegEngineTests/PlanarTests/testNonSquareOriginAndRejection \
  -only-testing:AnySegEngineTests/PointInferenceTests/testTamperedWeights \
  -only-testing:AnySegEngineTests/PointInferenceTests/testSyntheticPointMatchesMLX \
  -only-testing:AnySegEngineTests/VolumeTests/testStrokeExtentAndExclusion \
  -only-testing:AnySegEngineTests/VolumeTests/testStopsOnJump \
  -only-testing:AnySegEngineTests/VolumeTests/testBidirectionalReference test
```
