// SPDX-License-Identifier: MIT

import Foundation

extension FiniteVector3D {
    /// Unsigned angle in radians, in [0, pi]. Normalization is scale-safe;
    /// zero-length directions refuse through the existing spatial contract.
    /// atan2 retains resolution near parallel and antiparallel directions.
    public func angleRadians(to other: FiniteVector3D) throws -> Double {
        let first = try normalized().vector
        let second = try other.normalized().vector
        let sine = try first.cross(second).magnitude()
        let cosine = try first.dot(second)
        let angle = atan2(sine, cosine)
        return angle == 0 ? 0 : angle
    }
}
