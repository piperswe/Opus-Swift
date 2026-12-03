// Derived from celt/bands.c and celt/mathops.h. See LICENSE.
import Foundation

enum CELTMath {
    private static func fractionalMultiply(_ a: Int, _ b: Int) -> Int { (16384 + a * b) >> 15 }
    static func cosineQ15(_ angle: Int) -> Int {
        let square = (4096 + angle * angle) >> 13
        let inner = 8277 + fractionalMultiply(-626, square)
        let polynomial = -7651 + fractionalMultiply(square, inner)
        return 32768 - square + fractionalMultiply(square, polynomial)
    }

    static func log2Tangent(sine: Int, cosine: Int) -> Int {
        func contribution(_ x: Int) -> Int {
            let exponent = Int.bitWidth - x.leadingZeroBitCount
            let normal = x << (15 - exponent)
            return (exponent << 11) + fractionalMultiply(normal, fractionalMultiply(normal, -2597) + 7932)
        }
        return contribution(sine) - contribution(cosine)
    }

    // FLOAT_APPROX is the default on upstream ARM and x86 floating-point builds.
    static func log2(_ x: Float) -> Float {
        let exponent = Int(x.bitPattern >> 23) - 127
        let fraction = Float(bitPattern: x.bitPattern & 0x7fffff | 0x3f800000) - 1.5
        let polynomial = -0.41445418 + fraction * (0.95909232 + fraction * (-0.33951290 + fraction * 0.16541097))
        return Float(1 + exponent) + polynomial
    }

    static func exp2(_ x: Float) -> Float {
        let exponent = Int(floor(x))
        if exponent < -50 { return 0 }
        let fraction = x - Float(exponent)
        let polynomial = 0.99992522 + fraction * (0.69583354 + fraction * (0.22606716 + fraction * 0.078024523))
        return Float(bitPattern: (polynomial.bitPattern &+ (UInt32(truncatingIfNeeded: exponent) << 23)) & 0x7fffffff)
    }
}
