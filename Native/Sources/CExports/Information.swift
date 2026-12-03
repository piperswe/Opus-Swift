@_spi(CCompatibility) import Opus

@_cdecl("opus_strerror")
public func errorMessage(_ code: Int32) -> UnsafePointer<CChar> {
    let message: StaticString = code == 0 ? "success" : OpusError(rawValue: code)?.staticMessage ?? "unknown error"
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
