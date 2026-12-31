# AnySeg for IsiX

**Research and education only. Do not use for diagnosis or patient care.**
**Uso exclusivo em pesquisa e educação. Não use para diagnóstico ou atendimento a pacientes.**

AnySeg runs MedSAM2 locally in Swift with MLX and Metal on Apple silicon.
The plugin needs no Python runtime.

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
   discards the preview without adding ROIs. Undo of the entire insertion
   requires batch ROI undo support and undo enabled. The 1.1.1 catalog
   release requires IsiX 6.1.7 or later. Viewers with support for AnySeg
   structure labels recalculate the volume after edits. Earlier viewers
   show each slice's area after insertion.

A stroke guides the model. It does not trace an exact contour. Tracking stops
independently on either side when the target disappears, overlap falls too low
or area changes abruptly. It can stop early or follow a different structure.
Review every result. Changing slice before volume review cancels the session.

The command is available in the ROI tools menu with IsiXPluginKit API 1.
Hosts that support planar toolbar commands also offer the **AnySeg** button.
On a customized toolbar, use Customize Toolbar to add it. Use the Plugin Manager
in the GitHub edition. The App Store build can include the same plugin at build time.
Inference requires native Apple silicon and macOS 15 or newer. The universal
store bundle displays a compatibility notice on Intel or under Rosetta.

## Model and privacy

The plugin asks for confirmation once per session. After confirmation the first
point downloads [MedSAM2_latest.safetensors](https://huggingface.co/MedMLX/medsam2-mlx/tree/e41ebc8914094fee09f147acc8f86b37d4661497)
from Hugging Face. Only the model request goes out. The plugin sends no images,
patient metadata, coordinates or masks. The cache is in the host's Application
Support directory under `IsiX/AnySeg`. Delete this directory to remove the model.
The file must be 155906305 bytes and have SHA-256
`6064a53ce41cbb6ede8affb1e1071d9bc961992fa5031fa2d85a649f5fae10d7`.

The [original model terms](https://huggingface.co/wanglab/MedSAM2) apply
separately to the weights, which are excluded from source and release archives.
MedMLX converted WangLab’s original weights to MLX safetensors without retraining.
The plugin includes the [full weights notice](MedSAM2-Weights-NOTICE.txt)
alongside the [code credits](NOTICE) and the plugin’s [LGPL-3.0-only license](LICENSE).

## Build

Use Xcode with Swift 6.3 or later, the Metal toolchain, Python 3 and the
[IsiXPluginKit SDK](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/tag/v6.1.7).
Pass the directory containing `IsiXPluginKit.framework`.

```sh
python3 script/build.py --sdk /path/to/IsiXPluginKit-SDK-6.1.7 --arch arm64
```

The output is `build/Products/AnySeg.isixplugin`. The default local signature
is ad hoc. Use `--arch universal` for a store build. The Swift package exposes
`AnySegEngine` separately from the plugin. A caller supplies a `PlanarImage`
with row-major scalar values, pixel coordinates, level and window width, the
Metal library URL and the verified checkpoint URL. Use `preview` with a
`BrushPrompt` to get candidates and `propagate` with a selected candidate
and an asynchronous slice provider to track a volume. These methods return
cropped masks in source coordinates. The single-point `segment` method
returns a full-size row-major mask of 0 and 255. The build keeps FP32
matrix products local to this plugin.

## Focused checks

To verify the volume calculation on Apple silicon without a model or images,
set `SDK` to the absolute path of the folder containing `IsiXPluginKit.framework`.

```sh
mkdir -p build
xcrun swiftc -parse-as-library -swift-version 6 -F "$SDK" -Xlinker -rpath -Xlinker "$SDK" \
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
cp build/Products/AnySeg.isixplugin/Contents/Resources/mlx.metallib build/reference/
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
