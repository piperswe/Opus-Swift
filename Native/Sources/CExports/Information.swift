private let messages: [StaticString] = [
    "success", "invalid argument", "buffer too small", "internal error",
    "corrupted stream", "request not implemented", "invalid state", "memory allocation failed",
]

@_cdecl("opus_strerror")
public func errorMessage(_ code: Int32) -> UnsafePointer<CChar> {
    let message: StaticString = (-7...0).contains(code) ? messages[-Int(code)] : "unknown error"
    return UnsafeRawPointer(message.utf8Start).assumingMemoryBound(to: CChar.self)
}

@_cdecl("opus_get_version_string")
public func versionString() -> UnsafePointer<CChar> {
    #if FixedPoint
    let version: StaticString = "libopus 1.5.2-fixed"
    #else
    let version: StaticString = "libopus 1.5.2"
    #endif
    return UnsafeRawPointer(version.utf8Start).assumingMemoryBound(to: CChar.self)
}
