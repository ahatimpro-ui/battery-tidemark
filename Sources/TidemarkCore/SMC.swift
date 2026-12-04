import CSMC

/// Thin wrapper over the C AppleSMC client. Reads work as any user; writes need root.
public enum SMC {
  public static func read(_ key: String) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: 32)
    var size: UInt32 = 32
    let r = key.withCString { k in buf.withUnsafeMutableBufferPointer { smc_read(k, $0.baseAddress, &size, nil) } }
    return r == 0 ? Array(buf.prefix(Int(size))) : nil
  }

  @discardableResult
  public static func write(_ key: String, _ bytes: [UInt8]) -> Int32 {
    key.withCString { k in bytes.withUnsafeBufferPointer { smc_write(k, $0.baseAddress, UInt32($0.count)) } }
  }

  /// Little-endian 32-bit float key (e.g. TB0T battery temperature on Apple silicon).
  public static func float(_ key: String) -> Double? {
    guard let b = read(key), b.count == 4 else { return nil }
    let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    let v = Double(Float(bitPattern: bits))
    return v.isFinite ? v : nil
  }
}

public enum DarwinNotify {
  @discardableResult public static func post(_ name: String) -> UInt32 { name.withCString { tidemark_notify_post($0) } }
  /// The state attached to a Darwin notification (notify_get_state), or nil if it can't be read.
  public static func state(_ name: String) -> UInt64? {
    var v: UInt64 = 0
    return name.withCString { tidemark_notify_state($0, &v) } == 0 ? v : nil
  }
}
