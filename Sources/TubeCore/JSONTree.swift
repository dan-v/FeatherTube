import Foundation

/// Searches a decoded JSON answer depth first, in document order. It keeps its own list of what's left instead of calling itself:
/// an answer may nest 512 deep, and on a background thread, where answers are read, the stack runs out well before that.
/// Foundation's own containers throughout: a class check per level, not a bridging cast.
public enum JSONTree {
    enum Next {
        /// On into this object's values, or only into these.
        case descend, into([Any])
        /// Past this object, or finished.
        case skip, stop
    }

    static func walk(_ root: Any, _ visit: (NSDictionary) -> Next) {
        var left = [root]
        while let value = left.popLast() {
            if let object = value as? NSDictionary {
                switch visit(object) {
                case .descend: left.append(contentsOf: object.allValues.reversed())
                case .into(let children): left.append(contentsOf: children.reversed())
                case .skip: break
                case .stop: return
                }
            } else if let list = value as? NSArray {
                for child in list.reverseObjectEnumerator() { left.append(child) }
            }
        }
    }

    /// The first answer `match` gives for an object.
    public static func first<T>(in root: Any, _ match: (NSDictionary) -> T?) -> T? {
        var found: T?
        walk(root) { object in
            found = match(object)
            return found == nil ? .descend : .stop
        }
        return found
    }

    /// The first object stored under `key`.
    static func object(_ key: String, in root: Any) -> [String: Any]? { first(in: root) { $0[key] as? [String: Any] } }
}
