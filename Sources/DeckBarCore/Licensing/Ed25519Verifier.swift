import Foundation

/// Pure Swift SHA-512 (RFC 6234) and Ed25519 signature verification (RFC 8032).
/// Used on Linux and available for cross-platform verification tests so every
/// platform performs real cryptographic verification with zero external deps.
public enum Ed25519PureSwift {
    public static func verify(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, publicKey.count == 32 else { return false }
        let sigBytes = [UInt8](signature)
        let pkBytes = [UInt8](publicKey)
        let msgBytes = [UInt8](message)

        // Check S < L (strict canonical scalar check per RFC 8032 Section 5.1.7)
        let sBytes = Array(sigBytes[32..<64])
        if !Scalar25519.isCanonical(sBytes) {
            return false
        }

        // Decode public key A
        guard let pointA = ExtendedPoint.decode(pkBytes) else {
            return false
        }

        // Decode R from signature[0..<32]
        guard let pointR = ExtendedPoint.decode(Array(sigBytes[0..<32])) else {
            return false
        }

        // k = SHA-512(R || A || M) mod L
        var hashInput = [UInt8]()
        hashInput.reserveCapacity(64 + msgBytes.count)
        hashInput.append(contentsOf: sigBytes[0..<32])
        hashInput.append(contentsOf: pkBytes)
        hashInput.append(contentsOf: msgBytes)
        let digest = SHA512.hash(hashInput)
        let k = Scalar25519.reduce64(digest)
        let s = Scalar25519.fromCanonical32(sBytes)

        // Verify [s]B == R + [k]A  <=>  [s]B - [k]A == R (compare encoded bytes)
        let sB = ExtendedPoint.scalarMultBase(s)
        let kA = pointA.scalarMult(k)
        let rhs = pointR.add(kA)
        return sB.encode() == rhs.encode()
    }
}

// MARK: - SHA-512 (RFC 6234)

enum SHA512 {
    private static let k: [UInt64] = [
        0x428a_2f98_d728_ae22, 0x7137_4491_23ef_65cd, 0xb5c0_fbcf_ec4d_3b2f, 0xe9b5_dba5_8189_dbbc,
        0x3956_c25b_f348_b538, 0x59f1_11f1_b605_d019, 0x923f_82a4_af19_4f9b, 0xab1c_5ed5_da6d_8118,
        0xd807_aa98_a303_0242, 0x1283_5b01_4570_6fbe, 0x2431_85be_4ee4_b28c, 0x550c_7dc3_d5ff_b4e2,
        0x72be_5d74_f27b_896f, 0x80de_b1fe_3b16_96b1, 0x9bdc_06a7_25c7_1235, 0xc19b_f174_cf69_2694,
        0xe49b_69c1_9ef1_4ad2, 0xefbe_4786_384f_25e3, 0x0fc1_9dc6_8b8c_d5b5, 0x240c_a1cc_77ac_9c65,
        0x2de9_2c6f_592b_0275, 0x4a74_84aa_6ea6_e483, 0x5cb0_a9dc_bd41_fbd4, 0x76f9_88da_8311_53b5,
        0x983e_5152_ee66_dfab, 0xa831_c66d_2db4_3210, 0xb003_27c8_98fb_213f, 0xbf59_7fc7_beef_0ee4,
        0xc6e0_0bf3_3da8_8fc2, 0xd5a7_9147_930a_a725, 0x06ca_6351_e003_826f, 0x1429_2967_0a0e_6e70,
        0x27b7_0a85_46d2_2ffc, 0x2e1b_2138_5c26_c926, 0x4d2c_6dfc_5ac4_2aed, 0x5338_0d13_9d95_b3df,
        0x650a_7354_8baf_63de, 0x766a_0abb_3c77_b2a8, 0x81c2_c92e_47ed_aee6, 0x9272_2c85_1482_353b,
        0xa2bf_e8a1_4cf1_0364, 0xa81a_664b_bc42_3001, 0xc24b_8b70_d0f8_9791, 0xc76c_51a3_0654_be30,
        0xd192_e819_d6ef_5218, 0xd699_0624_5565_a910, 0xf40e_3585_5771_202a, 0x106a_a070_32bb_d1b8,
        0x19a4_c116_b8d2_d0c8, 0x1e37_6c08_5141_ab53, 0x2748_774c_df8e_eb99, 0x34b0_bcb5_e19b_48a8,
        0x391c_0cb3_c5c9_5a63, 0x4ed8_aa4a_e341_8acb, 0x5b9c_ca4f_7763_e373, 0x682e_6ff3_d6b2_b8a3,
        0x748f_82ee_5def_b2fc, 0x78a5_636f_4317_2f60, 0x84c8_7814_a1f0_ab72, 0x8cc7_0208_1a64_39ec,
        0x90be_fffa_2363_1e28, 0xa450_6ceb_de82_bde9, 0xbef9_a3f7_b2c6_7915, 0xc671_78f2_e372_532b,
        0xca27_3ece_ea26_619c, 0xd186_b8c7_21c0_c207, 0xeada_7dd6_cde0_eb1e, 0xf57d_4f7f_ee6e_d178,
        0x06f0_67aa_7217_6fba, 0x0a63_7dc5_a2c8_98a6, 0x113f_9804_bef9_0dae, 0x1b71_0b35_131c_471b,
        0x28db_77f5_2304_7d84, 0x32ca_ab7b_40c7_2493, 0x3c9e_be0a_15c9_bebc, 0x431d_67c4_9c10_0d4c,
        0x4cc5_d4be_cb3e_42b6, 0x597f_299c_fc65_7e2a, 0x5fcb_6fab_3ad6_faec, 0x6c44_198c_4a47_5817
    ]

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt64] = [
            0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
            0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f, 0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179
        ]

        let bitLength = UInt64(message.count) &* 8
        var padded = message
        padded.append(0x80)
        while padded.count % 128 != 112 {
            padded.append(0)
        }
        // 128-bit big-endian bit length (upper 64 bits are 0 for realistic message sizes)
        padded.append(contentsOf: [UInt8](repeating: 0, count: 8))
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8((bitLength >> shift) & 0xff))
        }

        var w = [UInt64](repeating: 0, count: 80)
        for offset in stride(from: 0, to: padded.count, by: 128) {
            for i in 0..<16 {
                let base = offset + i * 8
                var word: UInt64 = 0
                for j in 0..<8 {
                    word = (word << 8) | UInt64(padded[base + j])
                }
                w[i] = word
            }
            for i in 16..<80 {
                let s0 = rotr(w[i - 15], 1) ^ rotr(w[i - 15], 8) ^ (w[i - 15] >> 7)
                let s1 = rotr(w[i - 2], 19) ^ rotr(w[i - 2], 61) ^ (w[i - 2] >> 6)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0]
            var b = h[1]
            var c = h[2]
            var d = h[3]
            var e = h[4]
            var f = h[5]
            var g = h[6]
            var hh = h[7]

            for i in 0..<80 {
                let s1 = rotr(e, 14) ^ rotr(e, 18) ^ rotr(e, 41)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 28) ^ rotr(a, 34) ^ rotr(a, 39)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            h[5] = h[5] &+ f
            h[6] = h[6] &+ g
            h[7] = h[7] &+ hh
        }

        var output = [UInt8]()
        output.reserveCapacity(64)
        for word in h {
            for shift in stride(from: 56, through: 0, by: -8) {
                output.append(UInt8((word >> shift) & 0xff))
            }
        }
        return output
    }

    @inline(__always)
    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
        (x >> n) | (x << (64 - n))
    }
}

// MARK: - Field element GF(2^255 - 19) using 16 signed 16-bit-ish Int64 limbs (TweetNaCl style)

private struct FieldElement {
    // Each limb fits comfortably in Int64; carries keep limbs in ~[0, 65535].
    var v:
        (
            Int64, Int64, Int64, Int64, Int64, Int64, Int64, Int64,
            Int64, Int64, Int64, Int64, Int64, Int64, Int64, Int64
        )

    static let zero = FieldElement(v: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    static let one = FieldElement(v: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    // d = -121665 / 121666 mod p
    static let d = FieldElement(
        v: (
            0x78a3, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
            0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203
        ))

    // 2*d mod p
    static let d2 = FieldElement(
        v: (
            0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
            0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406
        ))

    // sqrt(-1) mod p = 2^((p-1)/4) mod p
    static let sqrtM1 = FieldElement(
        v: (
            0xa0b0, 0x4a0e, 0x1b27, 0xc4ee, 0xe478, 0xad2f, 0x1806, 0x2f43,
            0xd7a7, 0x3dfb, 0x0099, 0x2b4d, 0xdf0b, 0x4fc1, 0x2480, 0x2b83
        ))

    @inline(__always)
    subscript(index: Int) -> Int64 {
        get {
            switch index {
            case 0: v.0
            case 1: v.1
            case 2: v.2
            case 3: v.3
            case 4: v.4
            case 5: v.5
            case 6: v.6
            case 7: v.7
            case 8: v.8
            case 9: v.9
            case 10: v.10
            case 11: v.11
            case 12: v.12
            case 13: v.13
            case 14: v.14
            case 15: v.15
            default: 0
            }
        }
        set {
            switch index {
            case 0: v.0 = newValue
            case 1: v.1 = newValue
            case 2: v.2 = newValue
            case 3: v.3 = newValue
            case 4: v.4 = newValue
            case 5: v.5 = newValue
            case 6: v.6 = newValue
            case 7: v.7 = newValue
            case 8: v.8 = newValue
            case 9: v.9 = newValue
            case 10: v.10 = newValue
            case 11: v.11 = newValue
            case 12: v.12 = newValue
            case 13: v.13 = newValue
            case 14: v.14 = newValue
            case 15: v.15 = newValue
            default: break
            }
        }
    }

    static func add(_ a: FieldElement, _ b: FieldElement) -> FieldElement {
        var o = FieldElement.zero
        for i in 0..<16 { o[i] = a[i] &+ b[i] }
        return o
    }

    static func sub(_ a: FieldElement, _ b: FieldElement) -> FieldElement {
        var o = FieldElement.zero
        for i in 0..<16 { o[i] = a[i] &- b[i] }
        return o
    }

    static func carry(_ o: inout FieldElement) {
        for i in 0..<16 {
            o[i] = o[i] &+ (1 << 16)
            let c = o[i] >> 16
            let next = i + 1
            if i < 15 {
                o[next] = o[next] &+ (c - 1)
            } else {
                o[0] = o[0] &+ 38 * (c - 1)
            }
            o[i] = o[i] &- (c << 16)
        }
    }

    static func mul(_ a: FieldElement, _ b: FieldElement) -> FieldElement {
        var t = [Int64](repeating: 0, count: 31)
        for i in 0..<16 {
            let ai = a[i]
            for j in 0..<16 {
                t[i + j] = t[i + j] &+ ai &* b[j]
            }
        }
        for i in 0..<15 {
            t[i] = t[i] &+ 38 &* t[i + 16]
        }
        var o = FieldElement.zero
        for i in 0..<16 { o[i] = t[i] }
        carry(&o)
        carry(&o)
        return o
    }

    static func sqr(_ a: FieldElement) -> FieldElement {
        mul(a, a)
    }

    static func inv(_ z: FieldElement) -> FieldElement {
        var c = z
        for i in stride(from: 253, through: 0, by: -1) {
            c = sqr(c)
            if i != 2 && i != 4 {
                c = mul(c, z)
            }
        }
        return c
    }

    static func pow2523(_ z: FieldElement) -> FieldElement {
        var c = z
        for i in stride(from: 250, through: 0, by: -1) {
            c = sqr(c)
            if i != 1 {
                c = mul(c, z)
            }
        }
        return c
    }

    static func neg(_ a: FieldElement) -> FieldElement {
        sub(.zero, a)
    }

    static func unpack(_ bytes: [UInt8]) -> FieldElement {
        var o = FieldElement.zero
        for i in 0..<16 {
            o[i] = Int64(bytes[2 * i]) + (Int64(bytes[2 * i + 1]) << 8)
        }
        o[15] &= 0x7fff
        return o
    }

    func pack() -> [UInt8] {
        var t = self
        FieldElement.carry(&t)
        FieldElement.carry(&t)
        FieldElement.carry(&t)
        var m = FieldElement.zero
        for _ in 0..<2 {
            m[0] = t[0] &- 0xffed
            for i in 1..<15 {
                m[i] = t[i] &- 0xffff &- ((m[i - 1] >> 16) & 1)
                m[i - 1] &= 0xffff
            }
            m[15] = t[15] &- 0x7fff &- ((m[14] >> 16) & 1)
            let b = (m[15] >> 16) & 1
            m[14] &= 0xffff
            // Conditional swap if b == 0
            let mask = 0 &- (1 - b)
            for i in 0..<16 {
                let x = mask & (t[i] ^ m[i])
                t[i] ^= x
            }
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in 0..<16 {
            bytes[2 * i] = UInt8(t[i] & 0xff)
            bytes[2 * i + 1] = UInt8((t[i] >> 8) & 0xff)
        }
        return bytes
    }

    func parity() -> UInt8 {
        pack()[0] & 1
    }

    static func isEqual(_ a: FieldElement, _ b: FieldElement) -> Bool {
        a.pack() == b.pack()
    }
}

// MARK: - Scalar mod L (L = 2^252 + 27742317777372353535851937790883648493)

private enum Scalar25519 {
    private static let l: [UInt8] = [
        0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
        0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10
    ]

    private static let l64: [Int64] = l.map { Int64($0) }

    /// Returns true iff little-endian 32-byte scalar s satisfies 0 <= s < L.
    static func isCanonical(_ s: [UInt8]) -> Bool {
        guard s.count == 32 else { return false }
        for i in stride(from: 31, through: 0, by: -1) {
            if s[i] < l[i] { return true }
            if s[i] > l[i] { return false }
        }
        return false  // equal to L is non-canonical
    }

    static func fromCanonical32(_ bytes: [UInt8]) -> [UInt8] {
        bytes
    }

    /// Reduces a 64-byte little-endian integer modulo L, returning 32-byte little-endian scalar.
    static func reduce64(_ r: [UInt8]) -> [UInt8] {
        var x = [Int64](repeating: 0, count: 64)
        for i in 0..<64 { x[i] = Int64(r[i]) }

        for i in stride(from: 63, through: 32, by: -1) {
            var carry: Int64 = 0
            let xi = x[i]
            let start = i - 32
            let end = i - 12
            for j in start..<end {
                x[j] = x[j] &+ carry &- 16 &* xi &* l64[j - start]
                carry = (x[j] &+ 128) >> 8
                x[j] = x[j] &- (carry << 8)
            }
            x[end] = x[end] &+ carry
            x[i] = 0
        }

        var carry: Int64 = 0
        for j in 0..<32 {
            x[j] = x[j] &+ carry &- (x[31] >> 4) &* l64[j]
            carry = x[j] >> 8
            x[j] &= 255
        }
        for j in 0..<32 {
            x[j] = x[j] &- carry &* l64[j]
        }

        // One final conditional subtraction of L if still >= L
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            x[i + 1] = x[i + 1] &+ (x[i] >> 8)
            out[i] = UInt8(x[i] & 255)
        }
        return out
    }
}

// MARK: - Extended twisted Edwards point (X, Y, Z, T) on -x^2 + y^2 = 1 + d*x^2*y^2

private struct ExtendedPoint {
    var x: FieldElement
    var y: FieldElement
    var z: FieldElement
    var t: FieldElement

    static let identity = ExtendedPoint(x: .zero, y: .one, z: .one, t: .zero)

    // Base point B (RFC 8032 Section 5.1)
    static let base: ExtendedPoint = {
        let bx = FieldElement(
            v: (
                0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
                0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169
            ))
        let by = FieldElement(
            v: (
                0x6658, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
                0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666
            ))
        return ExtendedPoint(x: bx, y: by, z: .one, t: FieldElement.mul(bx, by))
    }()

    /// Decode a 32-byte RFC 8032 compressed point, strictly enforcing y < p.
    static func decode(_ bytes: [UInt8]) -> ExtendedPoint? {
        guard bytes.count == 32 else { return nil }
        let sign = (bytes[31] >> 7) & 1

        // Strictly reject non-canonical y >= p (2^255 - 19)
        var yBytes = bytes
        yBytes[31] &= 0x7f
        let pBytes: [UInt8] = [
            0xed, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
            0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f
        ]
        var isLessThanP = false
        for i in stride(from: 31, through: 0, by: -1) {
            if yBytes[i] < pBytes[i] {
                isLessThanP = true
                break
            }
            if yBytes[i] > pBytes[i] { return nil }
        }
        guard isLessThanP else { return nil }

        let y = FieldElement.unpack(bytes)
        let y2 = FieldElement.sqr(y)
        let num = FieldElement.sub(y2, .one)  // u = y^2 - 1
        let den = FieldElement.add(FieldElement.mul(y2, .d), .one)  // v = d*y^2 + 1

        // x = u * v^3 * (u * v^7)^((p-5)/8)
        let v3 = FieldElement.mul(FieldElement.sqr(den), den)
        let v7 = FieldElement.mul(FieldElement.sqr(v3), den)
        let uv3 = FieldElement.mul(num, v3)
        let uv7 = FieldElement.mul(num, v7)
        var x = FieldElement.mul(uv3, FieldElement.pow2523(uv7))

        // Check v * x^2 == u
        let vx2 = FieldElement.mul(den, FieldElement.sqr(x))
        if !FieldElement.isEqual(vx2, num) {
            x = FieldElement.mul(x, .sqrtM1)
            let vx2b = FieldElement.mul(den, FieldElement.sqr(x))
            if !FieldElement.isEqual(vx2b, num) {
                return nil
            }
        }

        // If x == 0 and sign bit is 1, encoding is invalid per RFC 8032
        let isZeroX = FieldElement.isEqual(x, .zero)
        if isZeroX && sign == 1 {
            return nil
        }
        if x.parity() != sign {
            x = FieldElement.neg(x)
        }

        return ExtendedPoint(x: x, y: y, z: .one, t: FieldElement.mul(x, y))
    }

    func encode() -> [UInt8] {
        let zi = FieldElement.inv(z)
        let tx = FieldElement.mul(x, zi)
        let ty = FieldElement.mul(y, zi)
        var out = ty.pack()
        out[31] ^= (tx.parity() << 7)
        return out
    }

    func add(_ other: ExtendedPoint) -> ExtendedPoint {
        let a = FieldElement.mul(FieldElement.sub(y, x), FieldElement.sub(other.y, other.x))
        let b = FieldElement.mul(FieldElement.add(y, x), FieldElement.add(other.y, other.x))
        let c = FieldElement.mul(FieldElement.mul(t, other.t), .d2)
        let d = FieldElement.mul(FieldElement.add(z, z), other.z)
        let e = FieldElement.sub(b, a)
        let f = FieldElement.sub(d, c)
        let g = FieldElement.add(d, c)
        let h = FieldElement.add(b, a)
        return ExtendedPoint(
            x: FieldElement.mul(e, f),
            y: FieldElement.mul(g, h),
            z: FieldElement.mul(f, g),
            t: FieldElement.mul(e, h)
        )
    }

    func scalarMult(_ scalar: [UInt8]) -> ExtendedPoint {
        var q = ExtendedPoint.identity
        let p = self
        for i in stride(from: 255, through: 0, by: -1) {
            q = q.add(q)
            let bit = (scalar[i >> 3] >> (i & 7)) & 1
            if bit == 1 {
                q = q.add(p)
            }
        }
        return q
    }

    static func scalarMultBase(_ scalar: [UInt8]) -> ExtendedPoint {
        base.scalarMult(scalar)
    }
}
