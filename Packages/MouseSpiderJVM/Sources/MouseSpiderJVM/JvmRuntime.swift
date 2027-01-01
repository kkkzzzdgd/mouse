import CMouseJVM
import Foundation

/// Swift wrapper around the embedded OpenJDK Zero VM (`CMouseJVM`).
///
/// A JVM process can only be started once; `start(runtimeDirectory:classPath:)` is idempotent.
public enum JvmRuntime {
    public enum JvmError: Error, CustomStringConvertible {
        case startFailed(String)
        case callFailed(String)

        public var description: String {
            switch self {
            case .startFailed(let reason): "JVM start failed: \(reason)"
            case .callFailed(let method): "JVM call failed: \(method)"
            }
        }
    }

    public static func start(runtimeDirectory: URL, classPath: URL) throws {
        let runtime = runtimeDirectory.path
        let cp = classPath.path
        var buffer = [CChar](repeating: 0, count: 512)
        let code: Int32 = runtime.withCString { runtimeC in
            cp.withCString { cpC in
                mouse_jvm_start(runtimeC, cpC, &buffer, Int32(buffer.count))
            }
        }
        guard code == 0 else {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            throw JvmError.startFailed(String(decoding: bytes, as: UTF8.self))
        }
    }

    public static func callString(
        _ className: String, _ method: String, signature: String, arg0: String? = nil, arg1: String? = nil
    ) throws -> String {
        let result: UnsafeMutablePointer<CChar>? = className.withCString { cls in
            method.withCString { mth in
                signature.withCString { sig in
                    withOptionalCString(arg0) { c0 in
                        withOptionalCString(arg1) { c1 in
                            mouse_jvm_call_static_string(cls, mth, sig, c0, c1)
                        }
                    }
                }
            }
        }
        guard let pointer = result else {
            throw JvmError.callFailed("\(className).\(method)")
        }
        defer { mouse_jvm_free(pointer) }
        let count = Int(strlen(pointer))
        let bytes = UnsafeRawBufferPointer(start: pointer, count: count)
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func callLong(_ className: String, _ method: String) -> Int64 {
        mouse_jvm_call_static_long(className, method)
    }

    private static func withOptionalCString<R>(
        _ value: String?, _ body: (UnsafePointer<CChar>?) -> R
    ) -> R {
        if let value {
            return value.withCString { body($0) }
        }
        return body(nil)
    }
}
