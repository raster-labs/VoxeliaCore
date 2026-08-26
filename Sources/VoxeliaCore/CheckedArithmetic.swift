// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCore requires Apple Silicon ARM64.")
#endif

public enum VoxeliaCheckedArithmetic {
    public static func product(_ operands: [Int], field: String) throws -> Int {
        var result = 1
        for operand in operands {
            guard operand >= 0 else {
                throw CoreContractError.negativeArithmeticOperand(field: field)
            }
            let (next, overflow) = result.multipliedReportingOverflow(by: operand)
            guard !overflow else {
                throw CoreContractError.arithmeticOverflow(field: field)
            }
            result = next
        }
        return result
    }

    public static func sum(_ operands: [Int], field: String) throws -> Int {
        var result = 0
        for operand in operands {
            guard operand >= 0 else {
                throw CoreContractError.negativeArithmeticOperand(field: field)
            }
            let (next, overflow) = result.addingReportingOverflow(operand)
            guard !overflow else {
                throw CoreContractError.arithmeticOverflow(field: field)
            }
            result = next
        }
        return result
    }
}
