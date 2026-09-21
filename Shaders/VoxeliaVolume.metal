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

static VoxeliaTrilinearSample trilinearCell(
    const device float *samples, uint3 dimensions, uint3 base, float3 fraction,
    bool relativeValues = false
) {
    float accumulated = 0.0f;
    float relativeSum = 0.0f;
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
        // The plane path retains small variation on a large scalar offset.
        // Keep the original weighted sum for finite-input differences that overflow.
        if (relativeValues) relativeSum += weight * (sample - firstIncludedValue);
        includedWeight += weight;
    }
    if (includedWeight <= 0.0f) {
        return {0.0f, 0.0f, true};
    }
    if (relativeValues && !constantIncludedValue && isfinite(relativeSum)) {
        const float centered = firstIncludedValue
            + (encounteredExcludedCorner ? relativeSum / includedWeight : relativeSum);
        if (isfinite(centered)) {
            return {centered, encounteredExcludedCorner ? clamp(includedWeight, 0.0f, 1.0f) : 1.0f, true};
        }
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
        min(uint(centered.x), dimensions.x - min(dimensions.x, 2u)),
        min(uint(centered.y), dimensions.y - min(dimensions.y, 2u)),
        min(uint(centered.z), dimensions.z - min(dimensions.z, 2u))
    );
    const float3 fraction = centered - float3(base);
    return trilinearCell(samples, dimensions, base, fraction);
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
    const float3 fastFraction = index - floor(index);
    if (stencilRadius == 1.0f && all(index >= 1.0f)
        && all(index < float3(dimensions - 2u))
        && all(fastFraction > 0.0f) && all(fastFraction < 1.0f)) {
        // The central eight corners contribute to all three differences.
        // Load them once, then load eight outer neighbours per axis.
        const uint3 base = uint3(index);
        const uint plane = dimensions.x * dimensions.y;
        const uint linear = (base.z * dimensions.y + base.y) * dimensions.x + base.x;
        const uint strides[3] = {1u, dimensions.x, plane};
        float central[8];
        bool valid = true;
        for (uint corner = 0; corner < 8; ++corner) {
            central[corner] = samples[linear + (corner & 1u)
                + ((corner >> 1u) & 1u) * dimensions.x + (corner >> 2u) * plane];
            valid = valid && as_type<uint>(central[corner]) != voxeliaExcludedSampleBitPattern;
        }
        float3 gradient = float3(0.0f);
        for (uint axis = 0; axis < 3; ++axis) {
            const uint otherAxis = (axis + 1u) % 3u;
            const uint lastAxis = (axis + 2u) % 3u;
            for (uint corner = 0; corner < 4; ++corner) {
                const uint otherOffset = corner & 1u;
                const uint lastOffset = corner >> 1u;
                const uint point = linear + otherOffset * strides[otherAxis]
                    + lastOffset * strides[lastAxis];
                const float low = samples[point - strides[axis]];
                const float high = samples[point + 2u * strides[axis]];
                valid = valid && as_type<uint>(low) != voxeliaExcludedSampleBitPattern
                    && as_type<uint>(high) != voxeliaExcludedSampleBitPattern;
                const uint centralCorner = (otherOffset << otherAxis) | (lastOffset << lastAxis);
                const float lowDifference = central[centralCorner | (1u << axis)] - low;
                const float highDifference = high - central[centralCorner];
                const float weight =
                    (otherOffset == 0 ? 1.0f - fastFraction[otherAxis] : fastFraction[otherAxis])
                    * (lastOffset == 0 ? 1.0f - fastFraction[lastAxis] : fastFraction[lastAxis]);
                gradient[axis] += ((1.0f - fastFraction[axis]) * lowDifference
                    + fastFraction[axis] * highDifference) * weight;
            }
        }
        if (!valid) {
            available = false;
            return float3(0.0f);
        }
        if (all(isfinite(gradient))) {
            available = true;
            gradient /= 2.0f * spacing;
            return xAxis * gradient.x + yAxis * gradient.y + zAxis * gradient.z;
        }
    }
    // In the interior, interpolation and a central difference commute.
    // Reuse one set of eight weights for all three gradient components
    // instead of reconstructing six complete scalar neighbourhoods.
    const float3 upper = float3(dimensions - 1u);
    if (all(index >= float3(stencilRadius)) && all(index < upper - float3(stencilRadius))) {
        const uint3 base = uint3(index);
        const float3 fraction = index - float3(base);
        const uint plane = dimensions.x * dimensions.y;
        const uint radius = uint(stencilRadius);
        float3 latticeGradient = float3(0.0f);
        bool finiteDifferences = true;
        for (uint corner = 0; corner < 8; ++corner) {
            const uint3 offset = uint3(corner & 1u, (corner >> 1u) & 1u, corner >> 2u);
            const float weight =
                (offset.x == 1u ? fraction.x : 1.0f - fraction.x) *
                (offset.y == 1u ? fraction.y : 1.0f - fraction.y) *
                (offset.z == 1u ? fraction.z : 1.0f - fraction.z);
            if (weight <= 0.0f) { continue; }
            const uint3 voxel = base + offset;
            const uint linear = voxel.x + voxel.y * dimensions.x + voxel.z * plane;
            const float3 low = float3(samples[linear - radius],
                samples[linear - radius * dimensions.x], samples[linear - radius * plane]);
            const float3 high = float3(samples[linear + radius],
                samples[linear + radius * dimensions.x], samples[linear + radius * plane]);
            if (any(as_type<uint3>(low) == uint3(voxeliaExcludedSampleBitPattern))
                || any(as_type<uint3>(high) == uint3(voxeliaExcludedSampleBitPattern))) {
                available = false;
                return float3(0.0f);
            }
            const float3 difference = high - low;
            if (!all(isfinite(difference))) {
                finiteDifferences = false;
                break;
            }
            latticeGradient += difference * weight;
        }
        if (finiteDifferences && all(isfinite(latticeGradient))) {
            available = true;
            const float3 gradient = latticeGradient / (2.0f * stencilRadius * spacing);
            return xAxis * gradient.x + yAxis * gradient.y + zAxis * gradient.z;
        }
    }
    // Edge clamping, half-voxel support and extreme-value arithmetic retain
    // the established reconstruction path.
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

// Closed polygon boundary, with the same explicit transverse edge tolerance
// and half-open crossing rule as Core's independent Double reference geometry.
static bool voxeliaClippingPolygonContains(
    const float2 point, const device float4 *vertices, const uint count, const float tolerance
) {
    bool inside = false;
    float2 previous = vertices[count - 1u].xy;
    for (uint vertexIndex = 0u; vertexIndex < count; ++vertexIndex) {
        const float2 current = vertices[vertexIndex].xy;
        const float2 edge = current - previous;
        const float scale = max(abs(edge.x), abs(edge.y));
        const float2 unitScale = edge / scale;
        const float2 delta = point - previous;
        const float distance = abs(delta.x * unitScale.y - delta.y * unitScale.x) / length(unitScale);
        if (distance <= tolerance && all(point >= min(previous, current))
            && all(point <= max(previous, current))) { return true; }
        if ((previous.y > point.y) != (current.y > point.y)) {
            const float crossing = previous.x + ((point.y - previous.y) / edge.y) * edge.x;
            if (point.x < crossing) { inside = !inside; }
        }
        previous = current;
    }
    return inside;
}

static bool voxeliaClippingContains(const float3 displacement, const device float4 *rows) {
    const uint planeCount = uint(rows[0].x), prismCount = uint(rows[0].y);
    uint offset = 1u;
    for (uint plane = 0u; plane < planeCount; ++plane) {
        const float4 point = rows[offset], normal = rows[offset + 1u];
        const float distance = dot(displacement - point.xyz, normal.xyz);
        if (normal.w > 0.5f ? distance < -point.w : distance > point.w) { return false; }
        offset += 2u;
    }
    for (uint prism = 0u; prism < prismCount; ++prism) {
        const float4 origin = rows[offset], xAxis = rows[offset + 1u], yAxis = rows[offset + 2u];
        const float3 delta = displacement - origin.xyz;
        const float2 point = float2(dot(delta, xAxis.xyz), dot(delta, yAxis.xyz));
        const uint count = uint(origin.w);
        const bool inside = voxeliaClippingPolygonContains(point, rows + offset + 3u, count, yAxis.w);
        if (xAxis.w > 0.5f ? inside : !inside) { return false; }
        offset += 3u + count;
    }
    return true;
}

// Byte addressing preserves independent, overlapping binary fields without
// interpolating categorical values or expanding the source to floats.
struct VoxeliaMaskLocation {
    bool inside;
    uint voxel;
    uint stride;
};

static VoxeliaMaskLocation voxeliaMaskLocationRelative(const float3 delta, const device float4 *maskRows) {
    const float3 maskIndex = float3(dot(delta, maskRows[2].xyz) / maskRows[2].w,
        dot(delta, maskRows[3].xyz) / maskRows[3].w, dot(delta, maskRows[4].xyz) / maskRows[4].w);
    const uint3 maskDimensions = uint3(maskRows[5].xyz);
    const bool inside = all(isfinite(maskIndex)) && all(maskIndex >= float3(-0.5f))
        && all(maskIndex < float3(maskDimensions) - 0.5f);
    uint voxel = 0u;
    if (inside) {
        const float3 lower = floor(maskIndex);
        const uint3 nearest = uint3(lower + select(float3(0.0f), float3(1.0f), maskIndex - lower >= 0.5f));
        voxel = (nearest.z * maskDimensions.y + nearest.y) * maskDimensions.x + nearest.x;
    }
    return {inside, voxel, as_type<uint>(maskRows[0].w)};
}

static VoxeliaMaskLocation voxeliaMaskLocation(const float3 displacement, const device float4 *maskRows) {
    return voxeliaMaskLocationRelative(displacement - maskRows[1].xyz, maskRows);
}

static bool voxeliaMaskBit(const device uchar *bytes, const uint mask, const uint stride, const uint voxel) {
    return (bytes[mask * stride + voxel / 8u] & (1u << (voxel % 8u))) != 0u;
}

static uint voxeliaClippingRowCount(const device float4 *rows) {
    uint offset = 1u + 2u * uint(rows[0].x);
    for (uint prism = 0u; prism < uint(rows[0].y); ++prism) {
        offset += 3u + uint(rows[offset].w);
    }
    return offset;
}

kernel void voxeliaVolumeRaycast(
    const device float *samples [[buffer(0)]],
    const device float4 *controlRows [[buffer(1)]],
    const device float4 *vectors [[buffer(2)]],
    const device uint4 *counts [[buffer(3)]],
    device float4 *output [[buffer(4)]],
    const device float2 *blockRanges [[buffer(5)]],
    const device uchar *maskBytes [[buffer(6)]],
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
    const uint sampleOptions = uint(vectors[8].w);
    const bool hasStoredValueExclusion = (sampleOptions & 1u) != 0u;
    const bool hasRegion = (sampleOptions & 2u) != 0u;
    const bool hasClipping = (sampleOptions & 4u) != 0u;
    const bool hasMasking = (sampleOptions & 8u) != 0u;
    const uint clippingOffset = 10u + (hasRegion ? 2u : 0u);
    const uint maskOffset = clippingOffset + (hasClipping ? voxeliaClippingRowCount(vectors + clippingOffset) : 0u);
    const device float4 *maskRows = vectors + maskOffset;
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
        // Preserve the complete-ray sample lattice and original interpolation
        // support. Cropping only decides whether this reconstruction position
        // contributes; it does not create a new field or move the sample phase.
        if (hasRegion && (any(index < vectors[10].xyz) || any(index > vectors[11].xyz))) {
            travelled += sampleLength;
            continue;
        }
        if (hasClipping && !voxeliaClippingContains(displacement, vectors + 10u + (hasRegion ? 2u : 0u))) {
            travelled += sampleLength;
            continue;
        }
        bool maskInside = false;
        uint maskVoxel = 0u;
        uint maskStride = 0u;
        if (hasMasking) {
            const VoxeliaMaskLocation location = voxeliaMaskLocation(displacement, maskRows);
            maskInside = location.inside;
            maskVoxel = location.voxel;
            maskStride = location.stride;
            if (maskRows[0].x >= 0.0f) {
                const bool visible = maskInside
                    ? (voxeliaMaskBit(maskBytes, uint(maskRows[0].x), maskStride, maskVoxel) != (maskRows[5].w > 0.5f))
                    : maskRows[0].y > 0.5f;
                if (!visible) { travelled += sampleLength; continue; }
            }
        }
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
            if (hasMasking && maskInside) {
                for (uint style = uint(maskRows[0].z); style > 0u; --style) {
                    const uint offset = 6u + (style - 1u) * 2u;
                    if (voxeliaMaskBit(maskBytes, uint(maskRows[offset].x), maskStride, maskVoxel)) {
                        classified = maskRows[offset + 1u];
                        break;
                    }
                }
            }
            if (physicalGradientHeadlight && classified.w > 0.001f) {
                bool gradientAvailable = false;
                const float3 gradient = physicalGradient(
                    vectors[8].z >= 1.5f
                        ? samples + dimensions.x * dimensions.y * dimensions.z : samples,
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
        // Once opacity is exactly one, every later finite contribution has
        // zero weight. Stop without introducing an opacity tolerance.
        if (accumulated.w == 1.0f) {
            break;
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

// Cubic B-spline: a nonnegative partition of unity with the same sixteen
// mapped-ray taps. It attenuates isolated ray variation without an earlier
// camera view, sharpening lobes, another pass, or another allocation.
static inline float voxeliaBSplineWeight(float t) {
    const float x = fabs(t);
    if (x < 1.0f) {
        return (4.0f + x * x * (3.0f * x - 6.0f)) / 6.0f;
    }
    if (x < 2.0f) {
        const float remaining = 2.0f - x;
        return remaining * remaining * remaining / 6.0f;
    }
    return 0.0f;
}

static float3 voxeliaQuantizeDisplay(float3 linear, uint2 position) {
    // Zero-mean ordered rounding over each 8x8 tile. One rank is shared by
    // all colour channels to avoid chromatic noise. No camera/time/history
    // enters the phase, so identical frames cannot shimmer while stopped.
    uint rank = 0u;
    for (uint bit = 0u; bit < 3u; ++bit) {
        const uint x = (position.x >> bit) & 1u;
        const uint y = (position.y >> bit) & 1u;
        rank |= (x ^ y) << (5u - 2u * bit);
        rank |= y << (4u - 2u * bit);
    }
    const float phase = (float(rank) + 0.5f) / 64.0f - 0.5f;
    const float3 encoded = select(
        1.055f * pow(linear, float3(1.0f / 2.4f)) - 0.055f,
        12.92f * linear, linear <= float3(0.0031308f));
    // Pick an adjacent sRGB8 code, then return its linear centre so the
    // render target applies its sRGB transfer exactly once. Retain Float
    // precision through this boundary instead of rounding to half first.
    const float3 code = clamp(floor(encoded * 255.0f + 0.5f + phase), 0.0f, 255.0f) / 255.0f;
    return select(pow((code + 0.055f) / 1.055f, float3(2.4f)),
        code / 12.92f, code <= float3(0.04045f));
}

static float4 voxeliaReconstructPresentation(
    VoxeliaPresentationVertex input,
    const device float4 *pixels,
    const device uint4 *counts,
    const device float4 *vectors,
    device float4 *history
) {
    const uint columns = counts[1].x;
    const uint rows = counts[1].y;
    const uint reconstructionRadius = counts[1].w;
    const bool edgePreserving = reconstructionRadius == 9u;
    const bool cubicBSpline = reconstructionRadius == 8u || edgePreserving;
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
        return float4(0.0f);
    }
    const uint index = position.x + position.y * presentationColumns;
    float4 reconstructed;
    if (presentationColumns != columns || presentationRows != rows || cubicBSpline) {
        // Presentation raster mapping: the ray raster is smaller than the
        // presented one and its end rays sit on the end presented pixels, so
        // each presented pixel is reconstructed from the sixteen nearest rays
        // with the selected edge-clamped cubic kernel. The rays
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
        // Choose the kernel and evaluate each axis once. The same four
        // column weights serve every row of the sixteen-tap reconstruction.
        float4 rowWeights;
        float4 columnWeights;
        if (cubicBSpline) {
            rowWeights = float4(
                voxeliaBSplineWeight(-1.0f - fraction.y),
                voxeliaBSplineWeight(0.0f - fraction.y),
                voxeliaBSplineWeight(1.0f - fraction.y),
                voxeliaBSplineWeight(2.0f - fraction.y));
            columnWeights = float4(
                voxeliaBSplineWeight(-1.0f - fraction.x),
                voxeliaBSplineWeight(0.0f - fraction.x),
                voxeliaBSplineWeight(1.0f - fraction.x),
                voxeliaBSplineWeight(2.0f - fraction.x));
        } else {
            rowWeights = float4(
                voxeliaMitchellWeight(-1.0f - fraction.y),
                voxeliaMitchellWeight(0.0f - fraction.y),
                voxeliaMitchellWeight(1.0f - fraction.y),
                voxeliaMitchellWeight(2.0f - fraction.y));
            columnWeights = float4(
                voxeliaMitchellWeight(-1.0f - fraction.x),
                voxeliaMitchellWeight(0.0f - fraction.x),
                voxeliaMitchellWeight(1.0f - fraction.x),
                voxeliaMitchellWeight(2.0f - fraction.x));
        }
        for (int rowOffset = -1; rowOffset <= 2; ++rowOffset) {
            const float rowWeight = rowWeights[rowOffset + 1];
            const uint row = uint(clamp(base.y + rowOffset, 0, lastRow));
            for (int columnOffset = -1; columnOffset <= 2; ++columnOffset) {
                const float columnWeight = columnWeights[columnOffset + 1];
                const float weight = rowWeight * columnWeight;
                const uint column = uint(clamp(base.x + columnOffset, 0, lastColumn));
                accumulated += pixels[column + row * columns] * weight;
                weightSum += weight;
            }
        }
        // Clamp roundoff and Mitchell's negative lobes to the displayable range.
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
    // Refine only current-frame colour. The range weights exclude contrast
    // and coverage edges; the original cubic alpha remains authoritative.
    // The support is fixed at 36 ray taps, with no allocation or extra pass.
    if (edgePreserving) {
        const float2 scale = float2(
            columns > 1u ? float(columns - 1u) / float(max(presentationColumns, 2u) - 1u) : 0.0f,
            rows > 1u ? float(rows - 1u) / float(max(presentationRows, 2u) - 1u) : 0.0f);
        const float2 sample = float2(position) * scale;
        const int2 base = int2(floor(sample));
        const float2 fraction = sample - float2(base);
        float3 filtered = float3(0.0f);
        float weightSum = 0.0f;
        float rowWeights[6];
        float columnWeights[6];
        for (int offset = 0; offset < 6; ++offset) {
            rowWeights[offset] = voxeliaBSplineWeight((float(offset - 2) - fraction.y) / 1.5f);
            columnWeights[offset] = voxeliaBSplineWeight((float(offset - 2) - fraction.x) / 1.5f);
        }
        for (int rowOffset = -2; rowOffset <= 3; ++rowOffset) {
            const float rowWeight = rowWeights[rowOffset + 2];
            for (int columnOffset = -2; columnOffset <= 3; ++columnOffset) {
                const float columnWeight = columnWeights[columnOffset + 2];
                const uint2 neighbourPosition = uint2(clamp(base + int2(columnOffset, rowOffset),
                    int2(0), int2(columns - 1u, rows - 1u)));
                const float4 neighbour = pixels[neighbourPosition.x + neighbourPosition.y * columns];
                const float4 delta = neighbour - reconstructed;
                const float distance = dot(delta.xyz, delta.xyz) / (3.0f * 0.12f * 0.12f)
                    + delta.w * delta.w / (0.05f * 0.05f);
                const float range = max(0.0f, 1.0f - distance);
                const float weight = columnWeight * rowWeight * range * range;
                filtered += neighbour.xyz * weight;
                weightSum += weight;
            }
        }
        if (weightSum > 0.0f) {
            reconstructed.xyz = min(filtered / weightSum, reconstructed.w);
        }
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
    return clamp(reconstructed, 0.0f, 1.0f);
}

// Preserve the established floating-point reconstruction entry point.
fragment half4 voxeliaPresentationFragment(
    VoxeliaPresentationVertex input [[stage_in]],
    const device float4 *pixels [[buffer(0)]],
    const device uint4 *counts [[buffer(1)]],
    const device float4 *vectors [[buffer(2)]],
    device float4 *history [[buffer(3)]]
) {
    return half4(voxeliaReconstructPresentation(input, pixels, counts, vectors, history));
}

// The production executor binds this to its sRGB8 display target. Quantizing
// only here leaves the raw rays and retained linear history untouched.
fragment float4 voxeliaDisplayFragment(
    VoxeliaPresentationVertex input [[stage_in]],
    const device float4 *pixels [[buffer(0)]],
    const device uint4 *counts [[buffer(1)]],
    const device float4 *vectors [[buffer(2)]],
    device float4 *history [[buffer(3)]]
) {
    const float4 linear = voxeliaReconstructPresentation(input, pixels, counts, vectors, history);
    return float4(min(voxeliaQuantizeDisplay(linear.xyz, uint2(input.position.xy)), linear.w), linear.w);
}

// Generic plane pass. Source samples already carry their explicit corner-value
// transform and exclusion sentinel. No format or medical policy is inferred.
// A large normal denominator can have a subnormal reciprocal, which the
// device may flush to zero. Scaling by an exact power of two keeps this ratio
// in normal range and also avoids overflowing a large opposite-sign difference.
static float planeWindowRatio(float input, float centre, float width) {
    if (width > 0x1p126f) {
        const float scale = 0x1p-64f;
        return (input * scale - centre * scale) / (width * scale);
    }
    return (input - centre) / width;
}

static float planeDisplayStage(
    float input, uint4 header, float4 parameters, const device float4 *tables
) {
    if (header.x == 0) return input;
    if (!isfinite(input)) return NAN;
    float value;
    if (header.x <= 3) {
        float normalized;
        const float centre = parameters.x;
        const float width = parameters.y;
        if (header.x == 1 && width == 1.0f) {
            normalized = input <= centre - 0.5f ? 0.0f : 1.0f;
        } else if (header.x <= 2) {
            const float offset = header.x == 1 ? 0.5f : 0.0f;
            const float span = header.x == 1 ? width - 1.0f : width;
            normalized = clamp(planeWindowRatio(input, centre - offset, span) + 0.5f, 0.0f, 1.0f);
        } else {
            const float exponent = 4.0f * planeWindowRatio(input, centre, width);
            const float exponential = exp(-abs(exponent));
            normalized = exponent >= 0.0f ? 1.0f / (1.0f + exponential)
                                         : exponential / (1.0f + exponential);
        }
        // Direct range interpolation avoids an additional invert subtraction.
        if (header.y != 0) normalized = 1.0f - normalized;
        return parameters.z + normalized * (parameters.w - parameters.z);
    }
    const device float4 *entries = tables + header.z;
    const uint last = header.w - 1;
    if (header.x <= 5) {
        if (last == 0) value = entries[0].y;
        else {
            const float coordinate = (input - parameters.x) / parameters.y;
            if (!isfinite(coordinate)) return NAN;
            const float bounded = clamp(coordinate, 0.0f, float(last));
            if (header.x == 4) value = entries[uint(floor(bounded + 0.5f))].y;
            else {
                const uint lower = uint(floor(bounded));
                const uint upper = min(lower + 1, last);
                value = entries[lower].y + (entries[upper].y - entries[lower].y) * (bounded - float(lower));
            }
        }
    } else {
        if (input <= entries[0].x) value = entries[0].y;
        else if (input >= entries[last].x) value = entries[last].y;
        else {
            uint lower = 0;
            uint upper = last;
            while (upper - lower > 1) {
                const uint middle = lower + (upper - lower) / 2;
                if (input < entries[middle].x) upper = middle;
                else lower = middle;
            }
            const float fraction = (input - entries[lower].x) / (entries[upper].x - entries[lower].x);
            value = entries[lower].y + (entries[upper].y - entries[lower].y) * fraction;
        }
    }
    return header.y == 0 ? value : parameters.z + parameters.w - value;
}

static uint planeDisplayStageCount(const device uint4 *counts) {
    return (counts[2].w & 0x200u) != 0u ? 3u : 2u;
}

static float planeDisplayPipeline(
    float value, uint channel, const device uint4 *counts,
    const device float4 *vectors, const device float4 *tables
) {
    const uint stageCount = planeDisplayStageCount(counts);
    const uint stage = channel * stageCount;
    const float mapped = planeDisplayStage(value, counts[3 + stage], vectors[6 + stage], tables);
    const float output = planeDisplayStage(mapped, counts[4 + stage], vectors[7 + stage], tables);
    return stageCount == 3u ? planeDisplayStage(output, counts[5 + stage], vectors[8 + stage], tables) : output;
}

static float3 planeLinearRGB(float3 encoded) {
    return select(pow((encoded + 0.055f) / 1.055f, float3(2.4f)),
                  encoded / 12.92f, encoded <= float3(0.04045f));
}

static void planeInvalidOutput(device float4 *output, uint index, device atomic_uint *error) {
    output[index] = float4(NAN);
    atomic_store_explicit(error, 1u, memory_order_relaxed);
}

static float3 planeEncodedRGB(float3 linear) {
    return select(1.055f * pow(linear, float3(1.0f / 2.4f)) - 0.055f,
                  12.92f * linear, linear <= float3(0.0031308f));
}

// Plane masking uses the same categorical world geometry and packed lookup as
// volume masking. The caller supplies a separate depth grid and any/all rule.
static bool voxeliaPlaneMaskMembership(const device uchar *bytes, const device float4 *rows,
    const device float4 *grid, const uint4 control, const uint2 pixel, const uint mask, const bool outside,
    const float3 maskOrigin) {
    const float3 base = float(pixel.x) * grid[0].xyz + float(pixel.y) * grid[1].xyz;
    for (uint index = 0u; index < control.x; ++index) {
        const float fraction = control.x == 1u ? 0.0f : float(index) / float(control.x - 1u);
        const float offset = index == 0u ? grid[3].x :
            (index == control.x - 1u ? grid[3].y : grid[3].x + (grid[3].y - grid[3].x) * fraction);
        const VoxeliaMaskLocation location = voxeliaMaskLocationRelative(base + grid[2].xyz * offset - maskOrigin, rows);
        const bool included = location.inside ? voxeliaMaskBit(bytes, mask, location.stride, location.voxel) : outside;
        if (control.y == 0u && included) return true;
        if (control.y == 1u && !included) return false;
    }
    return control.y == 1u;
}

// Preserve a small index fraction when the integer index is large. These
// error terms require ordered arithmetic even when the rest of the shader uses
// fast math. Only plane coordinate construction uses this two-Float expansion.
struct VoxeliaPlaneCoordinate { float3 high; float3 low; };

static VoxeliaPlaneCoordinate planeCoordinateAdd(VoxeliaPlaneCoordinate a, VoxeliaPlaneCoordinate b) {
#pragma clang fp reassociate(off) contract(off)
    const float3 sum = a.high + b.high;
    const float3 v = sum - a.high;
    const float3 error = (a.high - (sum - v)) + (b.high - v) + a.low + b.low;
    const float3 high = sum + error;
    return {high, error - (high - sum)};
}

static VoxeliaPlaneCoordinate planeCoordinateMultiply(VoxeliaPlaneCoordinate a, VoxeliaPlaneCoordinate b) {
#pragma clang fp reassociate(off) contract(off)
    const float3 product = a.high * b.high;
    const float3 error = fma(a.high, b.high, -product) + a.high * b.low + a.low * b.high + a.low * b.low;
    const float3 high = product + error;
    return {high, error - (high - product)};
}

static VoxeliaPlaneCoordinate planePrecisePosition(
    const device float4 *vectors, const device float4 *low, uint2 pixel, uint sample, uint sampleCount
) {
    const VoxeliaPlaneCoordinate origin = {vectors[0].xyz, low[0].xyz};
    const VoxeliaPlaneCoordinate column = {vectors[1].xyz, low[1].xyz};
    const VoxeliaPlaneCoordinate row = {vectors[2].xyz, low[2].xyz};
    const VoxeliaPlaneCoordinate depth = {vectors[3].xyz, low[3].xyz};
    VoxeliaPlaneCoordinate offset = {float3(vectors[4].x), float3(low[4].x)};
    if (sample > 0u) {
        if (sample == sampleCount - 1u) offset = {float3(vectors[4].y), float3(low[4].y)};
        else offset = planeCoordinateAdd(offset, planeCoordinateMultiply(
            {float3(low[4].z), float3(low[4].w)}, {float3(sample), float3(0.0f)}));
    }
    return planeCoordinateAdd(planeCoordinateAdd(planeCoordinateAdd(origin,
        planeCoordinateMultiply(column, {float3(pixel.x), float3(0.0f)})),
        planeCoordinateMultiply(row, {float3(pixel.y), float3(0.0f)})), planeCoordinateMultiply(depth, offset));
}

static VoxeliaTrilinearSample planePreciseSample(
    const device float *samples, uint3 dimensions, VoxeliaPlaneCoordinate position
) {
#pragma clang fp reassociate(off) contract(off)
    const float3 upper = float3(dimensions - 1u);
    const float3 rim = upper + 0.5f;
    if (any(position.high < -0.5f) || any(position.high > rim)
        || any((position.high == -0.5f) & (position.low < 0.0f))
        || any((position.high == rim) & (position.low > 0.0f))) return {0.0f, 0.0f, false};
    const bool3 below = (position.high < 0.0f) | ((position.high == 0.0f) & (position.low < 0.0f));
    const bool3 above = (position.high > upper) | ((position.high == upper) & (position.low > 0.0f));
    const float3 high = select(select(position.high, float3(0.0f), below), upper, above);
    const float3 low = select(position.low, float3(0.0f), below | above);
    float3 cell = floor(high);
    cell -= select(float3(0.0f), float3(1.0f), (high - cell) + low < 0.0f);
    const uint3 base = min(uint3(cell), dimensions - min(dimensions, uint3(2u)));
    const float3 fraction = (high - float3(base)) + low;
    return trilinearCell(samples, dimensions, base, fraction, true);
}

// Source addresses follow the shared Imaging world query. The GPU still reads
// original values and performs exclusions, calibration, projection and mapping.
static uint planeNearestAddress(
    const device float4 *tables, uint3 dimensions, uint3 extent,
    uint4 descriptor, uint2 pixel, uint sampleIndex
) {
    const device uint *addresses = reinterpret_cast<const device uint *>(tables) + descriptor.y;
    uint address;
    if ((descriptor.x & 0x100u) != 0u) {
        const ulong offset = ulong(sampleIndex) * extent.x * extent.y
            + ulong(pixel.y) * extent.x + pixel.x;
        address = addresses[offset];
    } else {
        const uint4 lengths = uint4(1u, extent);
        const uint4 positions = uint4(0u, pixel.x, pixel.y, sampleIndex);
        uint3 voxel;
        ulong offset = 0;
        for (uint axis = 0; axis < 3; ++axis) {
            const uint binding = (descriptor.x >> (axis * 2u)) & 3u;
            voxel[axis] = addresses[offset + positions[binding]];
            offset += lengths[binding];
        }
        if (any(voxel == uint3(0xffffffffu))) return 0xffffffffu;
        address = voxel.x + voxel.y * dimensions.x + voxel.z * dimensions.x * dimensions.y;
    }
    return address;
}

static VoxeliaTrilinearSample planeNearestAddressSample(
    const device float *samples, const device float4 *tables,
    const device uint4 *counts, uint2 pixel, uint sampleIndex
) {
    const uint4 descriptor = counts[3u + counts[2].x * planeDisplayStageCount(counts)];
    const uint address = planeNearestAddress(tables, counts[0].xyz, counts[1].xyz, descriptor, pixel, sampleIndex);
    if (address == 0xffffffffu) return {0.0f, 0.0f, false};
    const float value = samples[address];
    return isExcludedSample(value) ? VoxeliaTrilinearSample{0.0f, 0.0f, false}
                                   : VoxeliaTrilinearSample{value, 1.0f, true};
}

// Optional row descriptor follows the existing nearest and mask controls.
static uint4 planeRowGeometryDescriptor(const device uint4 *counts) {
    const uint stages = counts[2].x * planeDisplayStageCount(counts);
    return counts[3u + stages + (counts[0].w == 0u ? 1u : 0u)
        + ((counts[2].w & 0x100u) != 0u ? 1u : 0u)];
}

kernel void voxeliaScalarPlane(
    const device float *samples [[buffer(0)]],
    const device float4 *vectors [[buffer(1)]],
    const device uint4 *counts [[buffer(2)]],
    const device float4 *tables [[buffer(3)]],
    device float4 *output [[buffer(4)]],
    device atomic_uint *error [[buffer(5)]],
    const device uchar *maskBytes [[buffer(6)]],
    const device uchar *scalarOverlayBytes [[buffer(7)]],
    uint2 pixel [[thread_position_in_grid]]
) {
    if (any(pixel >= counts[1].xy)) return;
    const uint3 dimensions = counts[0].xyz;
    float reduced = 0.0f;
    float coverageSum = 0.0f;
    for (uint index = 0; index < counts[1].z; ++index) {
        VoxeliaTrilinearSample sample;
        if (counts[0].w == 0u) {
            sample = planeNearestAddressSample(samples, tables, counts, pixel, index);
        } else {
            const device float4 *high = vectors;
            const device float4 *low = vectors + 6u + counts[2].x * planeDisplayStageCount(counts);
            uint2 localPixel = pixel;
            if ((counts[2].w & 0x400u) != 0u) {
                const uint4 descriptor = planeRowGeometryDescriptor(counts);
                high = vectors + descriptor.x + pixel.y * descriptor.y;
                low = high + 5u;
                localPixel.y = 0u;
            }
            const VoxeliaPlaneCoordinate precise = planePrecisePosition(high, low, localPixel, index, counts[1].z);
            if (!all(isfinite(precise.high)) || !all(isfinite(precise.low))) {
                planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return;
            }
            sample = planePreciseSample(samples, dimensions, precise);
        }
        if (!sample.inside || sample.coverage <= 0.0f) continue;
        const float value = sample.value * vectors[4].z + vectors[4].w;
        if (!isfinite(value)) { planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return; }
        const float weight = coverageSum + sample.coverage;
        if (coverageSum == 0.0f) reduced = value;
        else if (counts[1].w == 0) reduced = max(reduced, value);
        else if (counts[1].w == 1) reduced = min(reduced, value);
        else {
            // Relative interpolation preserves a repeated sample exactly and
            // avoids separately rounding two large weighted offsets.
            const float difference = value - reduced;
            const float centered = reduced + difference * (sample.coverage / weight);
            reduced = isfinite(difference) && isfinite(centered) ? centered
                : reduced * (coverageSum / weight) + value * (sample.coverage / weight);
        }
        coverageSum = weight;
    }
    if (!isfinite(reduced) || !isfinite(coverageSum)) {
        planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return;
    }
    float3 color = float3(0.0f);
    float3 mappedColor = float3(0.0f);
    float alpha = 0.0f;
    if (coverageSum > 0.0f) {
        color.x = planeDisplayPipeline(reduced, 0, counts, vectors, tables);
        color.y = counts[2].x == 1 ? color.x : planeDisplayPipeline(reduced, 1, counts, vectors, tables);
        color.z = counts[2].x == 1 ? color.x : planeDisplayPipeline(reduced, 2, counts, vectors, tables);
        if (!all(isfinite(color)) || any(color < float3(0.0f)) || any(color > float3(1.0f))) {
            planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return;
        }
        mappedColor = color;
        if (counts[2].z != 0) color = planeLinearRGB(color);
        alpha = counts[2].y == 0 ? 1.0f : clamp(coverageSum / float(counts[1].z), 0.0f, 1.0f);
    }
    bool tinted = false;
    const bool ordered = (counts[2].w & 0x1000u) != 0u;
    const device float4 *grid = vectors;
    const device float4 *maskRows = vectors;
    float3 maskOrigin = float3(0.0f);
    uint2 maskPixel = pixel;
    uint4 maskControl = uint4(0u);
    if (alpha > 0.0f && (counts[2].w & 0x100u) != 0u) {
        const uint stages = counts[2].x * planeDisplayStageCount(counts);
        grid = vectors + 6u + stages + 5u;
        maskRows = grid + 4u;
        maskOrigin = maskRows[1].xyz;
        if ((counts[2].w & 0x400u) != 0u) {
            const uint4 descriptor = planeRowGeometryDescriptor(counts);
            grid = vectors + descriptor.x + pixel.y * descriptor.y + 10u;
            maskOrigin = grid[4].xyz;
            maskPixel.y = 0u;
        }
        const uint4 control = counts[3u + stages + (counts[0].w == 0u ? 1u : 0u)];
        maskControl = control;
        bool visible = true;
        if (maskRows[0].x >= 0.0f) {
            const bool inverted = maskRows[5].w > 0.5f;
            const bool outside = (maskRows[0].y > 0.5f) != inverted;
            const bool included = voxeliaPlaneMaskMembership(maskBytes, maskRows, grid,
                control, maskPixel, uint(maskRows[0].x), outside, maskOrigin);
            visible = included != inverted;
        }
        if (!visible) {
            alpha = 0.0f;
            color = float3(0.0f);
        } else if (!ordered) {
            for (uint style = uint(maskRows[0].z); style > 0u; --style) {
                const uint offset = 6u + (style - 1u) * 2u;
                if (voxeliaPlaneMaskMembership(maskBytes, maskRows, grid, control, maskPixel,
                    uint(maskRows[offset].x), false, maskOrigin)) {
                    const float4 overlay = maskRows[offset + 1u];
                    if (overlay.w > 0.0f) {
                        color = color * (1.0f - overlay.w) + overlay.xyz * overlay.w;
                        tinted = true;
                    }
                    break;
                }
            }
        }
    }
    if (alpha > 0.0f && ((counts[2].w & 0x800u) != 0u || ordered)) {
        const uint descriptorIndex = 3u + counts[2].x * planeDisplayStageCount(counts)
            + (counts[0].w == 0u ? 1u : 0u) + ((counts[2].w & 0x100u) != 0u ? 1u : 0u)
            + ((counts[2].w & 0x400u) != 0u ? 1u : 0u);
        const bool hasScalar = (counts[2].w & 0x800u) != 0u;
        const uint4 overlay = hasScalar ? counts[descriptorIndex] : uint4(0u);
        const uint orderIndex = descriptorIndex + (hasScalar ? 1u + overlay.x * 3u : 0u);
        const uint layerCount = ordered ? counts[orderIndex].x : overlay.x;
        for (uint position = 0; position < layerCount; ++position) {
            const uint2 entry = ordered ? counts[orderIndex + 1u + position].xy : uint2(1u, position);
            if (entry.x == 0u) {
                const uint offset = 6u + entry.y * 2u;
                if (voxeliaPlaneMaskMembership(maskBytes, maskRows, grid, maskControl, maskPixel,
                    uint(maskRows[offset].x), false, maskOrigin)) {
                    const float4 appearance = maskRows[offset + 1u];
                    if (appearance.w > 0.0f) {
                        color = color * (1.0f - appearance.w) + appearance.xyz * appearance.w;
                        tinted = true;
                    }
                }
                continue;
            }
            const uint layer = entry.y;
            const device uint4 *control = counts + overlay.z + layer * 3u;
            const device float4 *style = vectors + overlay.y + layer * 2u;
            const uint address = planeNearestAddress(tables, control[0].xyz, uint3(counts[1].xy, 1u),
                uint4(control[0].w, control[1].z, 0u, 0u), pixel, 0u);
            if (address == 0xffffffffu) continue;
            if (control[1].y != 0xffffffffu) {
                const uchar assessment = scalarOverlayBytes[control[1].y + address / 8u];
                if ((assessment & (1u << (address % 8u))) == 0u) continue;
            }
            const float value = reinterpret_cast<const device float *>(scalarOverlayBytes)[control[1].x + address];
            if (isExcludedSample(value)) continue;
            const float strength = planeDisplayStage(value, control[2], style[0], tables) * style[1].w;
            if (!isfinite(strength) || strength < 0.0f || strength > 1.0f) {
                planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return;
            }
            if (strength > 0.0f) {
                color = color * (1.0f - strength) + style[1].xyz * strength;
                tinted = true;
            }
        }
    }
    const float backgroundWeight = vectors[5].w * (1.0f - alpha);
    float4 result = float4(color * alpha + vectors[5].xyz * backgroundWeight, alpha + backgroundWeight);
    if (!all(isfinite(result)) || any(result < float4(0.0f)) || any(result > float4(1.0f))) {
        planeInvalidOutput(output, pixel.x + pixel.y * counts[1].x, error); return;
    }
    // Explicit integer output: preserve already encoded opaque classification
    // at ties. Composited values cross the forward transfer exactly once.
    const uint rounding = counts[2].w & 0xFFu;
    if (rounding != 0u) {
        const float3 encoded = counts[2].z != 0u && alpha == 1.0f && !tinted
            ? mappedColor : planeEncodedRGB(result.xyz);
        const float4 scaled = clamp(float4(encoded, result.w), 0.0f, 1.0f) * 255.0f;
        const float4 codes = rounding == 1u ? rint(scaled) : floor(scaled + 0.5f);
        result = codes / 255.0f;
    }
    output[pixel.x + pixel.y * counts[1].x] = result;
}

// Pixel-exact presentation of already quantized sRGB8 components. The neutral
// count header carries only the output extent. No history, reconstruction or
// spatial dither applies. The attachment performs the inverse transfer's
// matching forward conversion once when storing its sRGB8 code.
fragment float4 voxeliaEncodedSRGB8Fragment(
    VoxeliaPresentationVertex input [[stage_in]],
    const device float4 *pixels [[buffer(0)]],
    const device uint4 *counts [[buffer(1)]]
) {
    const uint2 pixel = uint2(input.position.xy);
    if (any(pixel >= counts[0].xy)) return float4(0.0f);
    const float4 encoded = pixels[pixel.x + pixel.y * counts[0].x];
    return float4(planeLinearRGB(encoded.xyz), encoded.w);
}
