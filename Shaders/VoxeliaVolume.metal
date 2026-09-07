// SPDX-License-Identifier: MIT

#include <metal_stdlib>
using namespace metal;

constant uint voxeliaExcludedSampleBitPattern = 0x7FC005EDu;

struct VoxeliaTrilinearSample {
    float value;
    float coverage;
    bool inside;
};

static bool isExcludedSample(float value) {
    return as_type<uint>(value) == voxeliaExcludedSampleBitPattern;
}

static VoxeliaTrilinearSample trilinear(
    const device float *samples,
    uint3 dimensions,
    float3 index
) {
    const float3 upper = float3(dimensions - 1);
    if (any(index < float3(-0.5f)) || any(index > upper + float3(0.5f))) {
        return {0.0f, 0.0f, false};
    }
    const float3 centered = clamp(index, float3(0.0f), upper);
    const uint3 base = uint3(
        min(uint(centered.x), dimensions.x - 2),
        min(uint(centered.y), dimensions.y - 2),
        min(uint(centered.z), dimensions.z - 2)
    );
    const float3 fraction = centered - float3(base);
    float accumulated = 0.0f;
    float includedWeight = 0.0f;
    bool encounteredExcludedCorner = false;
    bool hasIncludedValue = false;
    bool constantIncludedValue = true;
    float firstIncludedValue = 0.0f;
    for (uint corner = 0; corner < 8; ++corner) {
        const uint3 offset = uint3(corner & 1, (corner >> 1) & 1, corner >> 2);
        const float weight =
            (offset.x == 1 ? fraction.x : 1.0f - fraction.x) *
            (offset.y == 1 ? fraction.y : 1.0f - fraction.y) *
            (offset.z == 1 ? fraction.z : 1.0f - fraction.z);
        if (weight <= 0.0f) {
            continue;
        }
        const uint3 voxel = base + offset;
        const float sample = samples[
            voxel.x + voxel.y * dimensions.x + voxel.z * dimensions.x * dimensions.y
        ];
        if (isExcludedSample(sample)) {
            encounteredExcludedCorner = true;
            continue;
        }
        if (!hasIncludedValue) {
            firstIncludedValue = sample;
            hasIncludedValue = true;
        } else if (sample != firstIncludedValue) {
            constantIncludedValue = false;
        }
        accumulated += weight * sample;
        includedWeight += weight;
    }
    if (includedWeight <= 0.0f) {
        return {0.0f, 0.0f, true};
    }
    if (!encounteredExcludedCorner) {
        // A convex combination of equal contributors is that exact value.
        // Preserve it before rounded products can create a false gradient
        // that the hard headlight would amplify into changing surface shade.
        return {constantIncludedValue ? firstIncludedValue : accumulated, 1.0f, true};
    }
    return {
        constantIncludedValue ? firstIncludedValue : accumulated / includedWeight,
        clamp(includedWeight, 0.0f, 1.0f),
        true,
    };
}

static float4 classify(
    const device float4 *controlRows,
    uint controlCount,
    float scalar
) {
    const float firstScalar = controlRows[0].x;
    const float lastScalar = controlRows[(controlCount - 1) * 2].x;
    if (scalar <= firstScalar) {
        return controlRows[1];
    }
    if (scalar >= lastScalar) {
        return controlRows[(controlCount - 1) * 2 + 1];
    }
    uint upper = 1;
    while (upper < controlCount && controlRows[upper * 2].x <= scalar) {
        ++upper;
    }
    const uint lower = upper - 1;
    const float lowScalar = controlRows[lower * 2].x;
    const float highScalar = controlRows[upper * 2].x;
    const float fraction = (scalar - lowScalar) / (highScalar - lowScalar);
    return mix(controlRows[lower * 2 + 1], controlRows[upper * 2 + 1], fraction);
}

static float3 physicalGradient(
    const device float *samples,
    uint3 dimensions,
    float3 index,
    float3 spacing,
    float3 xAxis,
    float3 yAxis,
    float3 zAxis,
    float stencilRadius,
    bool hasStoredValueExclusion,
    thread bool &available
) {
    // Central differences over `stencilRadius` voxels per side. Radius one is
    // the historical stencil; a wider radius averages acquisition noise out of
    // the surface normal at the cost of sub-stencil shading detail.
    const VoxeliaTrilinearSample xLow = trilinear(
        samples, dimensions, index - float3(stencilRadius, 0, 0)
    );
    const VoxeliaTrilinearSample xHigh = trilinear(
        samples, dimensions, index + float3(stencilRadius, 0, 0)
    );
    const VoxeliaTrilinearSample yLow = trilinear(
        samples, dimensions, index - float3(0, stencilRadius, 0)
    );
    const VoxeliaTrilinearSample yHigh = trilinear(
        samples, dimensions, index + float3(0, stencilRadius, 0)
    );
    const VoxeliaTrilinearSample zLow = trilinear(
        samples, dimensions, index - float3(0, 0, stencilRadius)
    );
    const VoxeliaTrilinearSample zHigh = trilinear(
        samples, dimensions, index + float3(0, 0, stencilRadius)
    );
    available = !hasStoredValueExclusion
        || (xLow.inside && xHigh.inside
            && yLow.inside && yHigh.inside
            && zLow.inside && zHigh.inside
            && xLow.coverage == 1.0f && xHigh.coverage == 1.0f
            && yLow.coverage == 1.0f && yHigh.coverage == 1.0f
            && zLow.coverage == 1.0f && zHigh.coverage == 1.0f);
    if (!available) {
        return float3(0.0f);
    }
    const float baseline = 2.0f * stencilRadius;
    return xAxis * ((xHigh.value - xLow.value) / (baseline * spacing.x))
        + yAxis * ((yHigh.value - yLow.value) / (baseline * spacing.y))
        + zAxis * ((zHigh.value - zLow.value) / (baseline * spacing.z));
}


// Conservative bounds are used only to reject provably empty rays.
// The relative guard covers rounding/reassociation of the short historical
// camera expressions; the normal-minimum guard also covers flushed subnormals.
// Bounds use safe math locally without changing the march's arithmetic mode.
static float outwardLow(float value) {
    #pragma METAL fp math_mode(safe)
    const float guard = max(fabs(value) * (32.0f * FLT_EPSILON), FLT_MIN);
    return nextafter(value - guard, -INFINITY);
}
static float outwardHigh(float value) {
    #pragma METAL fp math_mode(safe)
    const float guard = max(fabs(value) * (32.0f * FLT_EPSILON), FLT_MIN);
    return nextafter(value + guard, INFINITY);
}
static float2 projectedInterval(float3 low, float3 high, float3 axis, float spacing) {
    #pragma METAL fp math_mode(safe)
    const float3 a = select(high, low, axis >= 0.0f) * axis;
    const float3 b = select(low, high, axis >= 0.0f) * axis;
    const float lower = outwardLow(outwardLow(outwardLow(a.x) + outwardLow(a.y)) + outwardLow(a.z));
    const float upper = outwardHigh(outwardHigh(outwardHigh(b.x) + outwardHigh(b.y)) + outwardHigh(b.z));
    return float2(outwardLow(lower / spacing), outwardHigh(upper / spacing));
}
// Recompute bounds separately: sharing a rounded rayStart with the march
// would change its historical contraction opportunities and its pixel bits.
__attribute__((noinline)) static bool provablyEmptyRay(
    float3 cameraOrigin, float3 column, float3 row, float2 pixelSpacing, uint2 position,
    float3 view, float depth, float3 origin, float3 xAxis, float3 yAxis, float3 zAxis,
    float3 spacing, uint3 dimensions
) {
    #pragma METAL fp math_mode(safe)
    const float columnOffset = float(position.x) * pixelSpacing.x;
    const float rowOffset = float(position.y) * pixelSpacing.y;
    const float2 columnBounds = float2(outwardLow(columnOffset), outwardHigh(columnOffset));
    const float2 rowBounds = float2(outwardLow(rowOffset), outwardHigh(rowOffset));
    const float last = outwardHigh(outwardHigh(depth));
    const float3 extent = view * last;
    float3 low, high;
    for (uint axis = 0; axis < 3; ++axis) {
        const float cLow = column[axis] * (column[axis] >= 0 ? columnBounds.x : columnBounds.y);
        const float cHigh = column[axis] * (column[axis] >= 0 ? columnBounds.y : columnBounds.x);
        const float rLow = row[axis] * (row[axis] >= 0 ? rowBounds.x : rowBounds.y);
        const float rHigh = row[axis] * (row[axis] >= 0 ? rowBounds.y : rowBounds.x);
        const float startLow = outwardLow(outwardLow(cameraOrigin[axis] + outwardLow(cLow)) + outwardLow(rLow));
        const float startHigh = outwardHigh(outwardHigh(cameraOrigin[axis] + outwardHigh(cHigh)) + outwardHigh(rHigh));
        low[axis] = outwardLow(outwardLow(startLow + outwardLow(min(0.0f, extent[axis]))) - origin[axis]);
        high[axis] = outwardHigh(outwardHigh(startHigh + outwardHigh(max(0.0f, extent[axis]))) - origin[axis]);
    }
    if (!all(isfinite(low)) || !all(isfinite(high))) { return false; }
    const float2 x = projectedInterval(low, high, xAxis, spacing.x);
    const float2 y = projectedInterval(low, high, yAxis, spacing.y);
    const float2 z = projectedInterval(low, high, zAxis, spacing.z);
    if (!all(isfinite(x)) || !all(isfinite(y)) || !all(isfinite(z))) { return false; }
    const float3 lower = float3(x.x, y.x, z.x);
    const float3 upper = float3(x.y, y.y, z.y);
    return any(upper < -0.5f) || any(lower > float3(dimensions - 1u) + 0.5f);
}

kernel void voxeliaVolumeRaycast(
    const device float *samples [[buffer(0)]],
    const device float4 *controlRows [[buffer(1)]],
    const device float4 *vectors [[buffer(2)]],
    const device uint4 *counts [[buffer(3)]],
    device float4 *output [[buffer(4)]],
    const device float2 *blockRanges [[buffer(5)]],
    uint2 position [[thread_position_in_grid]]
) {
    const uint3 dimensions = counts[0].xyz;
    const uint controlCount = counts[0].w;
    const uint columns = counts[1].x;
    const uint rows = counts[1].y;
    const uint sampleCount = counts[1].z;
    if (position.x >= columns || position.y >= rows) {
        return;
    }

    const float3 volumeOrigin = vectors[0].xyz;
    const float3 volumeXAxis = vectors[1].xyz;
    const float3 volumeYAxis = vectors[2].xyz;
    const float3 volumeZAxis = vectors[3].xyz;
    const float3 volumeSpacing = float3(vectors[1].w, vectors[2].w, vectors[3].w);
    const float3 cameraOrigin = vectors[4].xyz;
    const float3 cameraColumn = vectors[5].xyz;
    const float3 cameraRow = vectors[6].xyz;
    const float3 cameraView = vectors[7].xyz;
    const float columnSpacing = vectors[5].w;
    const float rowSpacing = vectors[6].w;
    const float depth = vectors[7].w;
    const float stepLength = vectors[8].x;
    const float referenceLength = vectors[8].y;
    const bool physicalGradientHeadlight = vectors[8].z >= 0.5f;
    const bool hasStoredValueExclusion = vectors[8].w >= 0.5f;
    // Tenth row: consumer-supplied headlight policy. A non-positive ramp keeps
    // the historical hard shading; the stencil radius is never below one.
    const float gradientConfidenceRamp = vectors[9].x;
    const float gradientStencilRadius = max(vectors[9].y, 1.0f);
    // Resident block-range skipping. A resident frame packs the block edge
    // (fourth count of the third row; zero on every transient frame, which
    // never reads `blockRanges`), the scalar at or below which the material
    // is fully transparent (fourth lane of the first row) and the scalar at
    // or above which it is (fourth lane of the fifth row). `blockRanges`
    // holds one (minimum, maximum) per block over the block's voxels plus a
    // one-voxel halo, ignoring excluded voxels; a block without an included
    // voxel carries a minimum above its maximum.
    const uint blockEdge = counts[2].w;
    const float zeroBelow = vectors[0].w;
    const float zeroAbove = vectors[4].w;
    const bool skipEnabled = blockEdge > 0u;
    const uint3 blockCounts = (dimensions + blockEdge - 1u) / max(blockEdge, 1u);
    const float3 indexDirection = float3(
        dot(cameraView, volumeXAxis) / volumeSpacing.x,
        dot(cameraView, volumeYAxis) / volumeSpacing.y,
        dot(cameraView, volumeZAxis) / volumeSpacing.z
    );

    if (provablyEmptyRay(cameraOrigin, cameraColumn, cameraRow, float2(columnSpacing, rowSpacing),
        position, cameraView, depth, volumeOrigin, volumeXAxis, volumeYAxis, volumeZAxis,
        volumeSpacing, dimensions)) {
        output[position.y * columns + position.x] = float4(0.0f);
        return;
    }
    const float3 rayStart = cameraOrigin
        + cameraColumn * (float(position.x) * columnSpacing)
        + cameraRow * (float(position.y) * rowSpacing);
    float4 accumulated = float4(0.0f);
    float travelled = 0.0f;
    for (uint sampleIndex = 0; sampleIndex < sampleCount; ++sampleIndex) {
        const float remaining = depth - travelled;
        const float sampleLength = min(stepLength, remaining);
        if (sampleLength <= 0.0f) {
            break;
        }
        const float3 world = rayStart + cameraView * (travelled + sampleLength * 0.5f);
        const float3 displacement = world - volumeOrigin;
        const float3 index = float3(
            dot(displacement, volumeXAxis) / volumeSpacing.x,
            dot(displacement, volumeYAxis) / volumeSpacing.y,
            dot(displacement, volumeZAxis) / volumeSpacing.z
        );
        if (skipEnabled && all(index >= float3(0.0f)) && all(index < float3(dimensions))) {
            const uint3 block = uint3(index) / blockEdge;
            const float2 range = blockRanges[
                (block.z * blockCounts.y + block.y) * blockCounts.x + block.x
            ];
            if (range.x > range.y || range.y <= zeroBelow || range.x >= zeroAbove) {
                // Every sample of this block either has coverage zero (no
                // included voxel in the haloed footprint) or classifies to
                // opacity exactly zero: its trilinear value is a convex
                // combination of included corners, all inside the haloed
                // block's range, so it lies at or below `zeroBelow` (clamp
                // to, or interpolation between, transparent points) or at or
                // above `zeroAbove`. Zero opacity gives weight zero and
                // leaves `accumulated` untouched, and the headlight is gated
                // on a positive opacity, so stepping over the block changes
                // nothing. The march advances with the identical per-sample
                // arithmetic so `travelled` follows the unskipped sequence
                // bit for bit and the output stays byte-identical.
                float blockExit = remaining;
                for (int axis = 0; axis < 3; ++axis) {
                    const float direction = indexDirection[axis];
                    // Only an exactly parallel axis cannot cross a block
                    // boundary. A fixed epsilon depends on geometry units:
                    // small nonzero index motion can cross many blocks over
                    // a long physical ray and must bound the skip as well.
                    if (direction == 0.0f) {
                        continue;
                    }
                    const float boundary = direction > 0.0f
                        ? float((block[axis] + 1u) * blockEdge)
                        : float(block[axis] * blockEdge);
                    blockExit = min(blockExit, (boundary - index[axis]) / direction);
                }
                const uint skipCount = max(1u, uint(floor(blockExit / stepLength)));
                travelled += sampleLength;
                for (uint skipped = 1u; skipped < skipCount; ++skipped) {
                    const float skipRemaining = depth - travelled;
                    const float skipLength = min(stepLength, skipRemaining);
                    if (skipLength <= 0.0f) {
                        break;
                    }
                    travelled += skipLength;
                    ++sampleIndex;
                }
                continue;
            }
        }
        const VoxeliaTrilinearSample scalar = trilinear(samples, dimensions, index);
        if (scalar.inside && scalar.coverage > 0.0f) {
            float4 classified = classify(controlRows, controlCount, scalar.value);
            if (physicalGradientHeadlight && classified.w > 0.001f) {
                bool gradientAvailable = false;
                const float3 gradient = physicalGradient(
                    samples,
                    dimensions,
                    index,
                    volumeSpacing,
                    volumeXAxis,
                    volumeYAxis,
                    volumeZAxis,
                    gradientStencilRadius,
                    hasStoredValueExclusion,
                    gradientAvailable
                );
                const float gradientMagnitude = length(gradient);
                if (gradientAvailable && gradientMagnitude > 0.0001f) {
                    float3 normal = gradient / gradientMagnitude;
                    const float3 towardCamera = -cameraView;
                    if (dot(normal, towardCamera) < 0.0f) {
                        normal = -normal;
                    }
                    const float diffuse = max(dot(normal, towardCamera), 0.0f);
                    const float specular = pow(diffuse, 24.0f);
                    const float3 shaded = clamp(
                        classified.xyz * (0.22f + 0.72f * diffuse)
                            + float3(0.14f * specular),
                        float3(0.0f),
                        float3(1.0f)
                    );
                    if (gradientConfidenceRamp > 0.0f) {
                        // Gradient confidence: a gradient whose magnitude, in
                        // calibrated units per millimetre, lies below the ramp
                        // is dominated by acquisition noise and carries no
                        // surface direction. Such samples keep their unshaded
                        // material colour instead of a random shade, which
                        // otherwise composites into visible grain and flicker.
                        const float confidence = smoothstep(
                            0.0f, gradientConfidenceRamp, gradientMagnitude
                        );
                        classified.xyz = mix(classified.xyz, shaded, confidence);
                    } else {
                        classified.xyz = shaded;
                    }
                }
            }
            classified.w *= scalar.coverage;
            const float correctedOpacity = classified.w >= 1.0f
                ? 1.0f
                : 1.0f - pow(1.0f - classified.w, sampleLength / referenceLength);
            const float weight = (1.0f - accumulated.w) * correctedOpacity;
            accumulated.xyz += weight * classified.xyz;
            accumulated.w += weight;
        }
        travelled += sampleLength;
    }
    output[position.x + position.y * columns] = accumulated;
}

struct VoxeliaPresentationVertex {
    float4 position [[position]];
};

vertex VoxeliaPresentationVertex voxeliaPresentationVertex(
    uint vertexID [[vertex_id]]
) {
    constexpr float2 positions[3] = {
        float2(-1.0f, -1.0f),
        float2(3.0f, -1.0f),
        float2(-1.0f, 3.0f),
    };
    VoxeliaPresentationVertex output;
    output.position = float4(positions[vertexID], 0.0f, 1.0f);
    return output;
}

// Mitchell–Netravali reconstruction weight (B = C = 1/3) at a distance of
// `t` ray-raster pixels from the sample.
static inline float voxeliaMitchellWeight(float t) {
    const float b = 1.0f / 3.0f;
    const float c = 1.0f / 3.0f;
    const float x = fabs(t);
    if (x < 1.0f) {
        return ((12.0f - 9.0f * b - 6.0f * c) * x * x * x
                + (-18.0f + 12.0f * b + 6.0f * c) * x * x
                + (6.0f - 2.0f * b)) / 6.0f;
    }
    if (x < 2.0f) {
        return ((-b - 6.0f * c) * x * x * x
                + (6.0f * b + 30.0f * c) * x * x
                + (-12.0f * b - 48.0f * c) * x
                + (8.0f * b + 24.0f * c)) / 6.0f;
    }
    return 0.0f;
}

fragment half4 voxeliaPresentationFragment(
    VoxeliaPresentationVertex input [[stage_in]],
    const device float4 *pixels [[buffer(0)]],
    const device uint4 *counts [[buffer(1)]],
    const device float4 *vectors [[buffer(2)]],
    device float4 *history [[buffer(3)]]
) {
    const uint columns = counts[1].x;
    const uint rows = counts[1].y;
    const uint reconstructionRadius = counts[1].w;
    // Third count row: the presented raster the rays are mapped onto and
    // whether this frame writes the history raster. A zero raster maps the
    // rays one to one.
    const uint presentationColumns = counts[2].x == 0u ? columns : counts[2].x;
    const uint presentationRows = counts[2].y == 0u ? rows : counts[2].y;
    const bool historyWrite = counts[2].z != 0u;
    // Tenth vector row, z and w: the history weight this frame blends with
    // and whether the history raster holds a presented frame to blend.
    const float historyWeight = vectors[9].z;
    const bool historyPresented = vectors[9].w >= 0.5f;
    const uint2 position = uint2(input.position.xy);
    if (position.x >= presentationColumns || position.y >= presentationRows) {
        return half4(0.0h);
    }
    const uint index = position.x + position.y * presentationColumns;
    float4 reconstructed;
    if (presentationColumns != columns || presentationRows != rows) {
        // Presentation raster mapping: the ray raster is smaller than the
        // presented one and its end rays sit on the end presented pixels, so
        // each presented pixel is reconstructed from the sixteen nearest rays
        // with the edge-clamped Mitchell–Netravali kernel. The rays
        // themselves are unchanged.
        const float2 scale = float2(
            columns > 1u ? float(columns - 1u) / float(max(presentationColumns, 2u) - 1u) : 0.0f,
            rows > 1u ? float(rows - 1u) / float(max(presentationRows, 2u) - 1u) : 0.0f);
        const float2 sample = float2(position) * scale;
        const int2 base = int2(floor(sample));
        const float2 fraction = sample - float2(base);
        const int lastColumn = int(columns) - 1;
        const int lastRow = int(rows) - 1;
        float4 accumulated = float4(0.0f);
        float weightSum = 0.0f;
        for (int rowOffset = -1; rowOffset <= 2; ++rowOffset) {
            const float rowWeight = voxeliaMitchellWeight(float(rowOffset) - fraction.y);
            const uint row = uint(clamp(base.y + rowOffset, 0, lastRow));
            for (int columnOffset = -1; columnOffset <= 2; ++columnOffset) {
                const float weight = rowWeight
                    * voxeliaMitchellWeight(float(columnOffset) - fraction.x);
                const uint column = uint(clamp(base.x + columnOffset, 0, lastColumn));
                accumulated += pixels[column + row * columns] * weight;
                weightSum += weight;
            }
        }
        // The kernel's negative lobes never leave the displayable range in
        // the raster that is blended forward.
        reconstructed = clamp(accumulated / weightSum, 0.0f, 1.0f);
    } else if (reconstructionRadius == 0u) {
        reconstructed = pixels[index];
    } else {
        // Presentation reconstruction: an edge-clamped box average over the
        // committed neighbourhood of the ray raster, applied only while the
        // raster is mapped onto the drawable. The rays themselves are unchanged.
        const int radius = int(min(reconstructionRadius, 4u));
        const int lastColumn = int(columns) - 1;
        const int lastRow = int(rows) - 1;
        float4 accumulated = float4(0.0f);
        for (int rowOffset = -radius; rowOffset <= radius; ++rowOffset) {
            const uint row = uint(clamp(int(position.y) + rowOffset, 0, lastRow));
            for (int columnOffset = -radius; columnOffset <= radius; ++columnOffset) {
                const uint column = uint(clamp(int(position.x) + columnOffset, 0, lastColumn));
                accumulated += pixels[column + row * columns];
            }
        }
        const float neighbourCount = float((2 * radius + 1) * (2 * radius + 1));
        reconstructed = accumulated / neighbourCount;
    }
    // Temporal reconstruction: blend this frame's share of the history
    // raster into the current one, and keep the result as the history for
    // the next frame when this frame writes it.
    if (historyWeight > 0.0f && historyPresented) {
        reconstructed = mix(reconstructed, history[index], historyWeight);
    }
    if (historyWrite) {
        history[index] = reconstructed;
    }
    return half4(clamp(reconstructed, 0.0f, 1.0f));
}
