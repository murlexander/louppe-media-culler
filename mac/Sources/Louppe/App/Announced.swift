import Combine

/// `@Published` for a property nobody reads through `$`. It announces
/// `objectWillChange` before every write, as `@Published` does, but keeps the
/// value as plain storage: reading a `@Published` costs about 4,700
/// instructions, and changing one array element through it copies the array.
/// Both kinds can stand in one class.
@propertyWrapper
struct Announced<Value> {
    private var value: Value
    /// The owner's publisher, which never changes and is slow to look up.
    private var publisher: ObservableObjectPublisher?

    init(wrappedValue: Value) { value = wrappedValue }

    static subscript<Owner: ObservableObject>(
        _enclosingInstance owner: Owner,
        wrapped _: ReferenceWritableKeyPath<Owner, Value>,
        storage storage: ReferenceWritableKeyPath<Owner, Self>
    ) -> Value where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        // Inlined, the key path becomes a direct access to the stored value.
        @inline(__always) get { owner[keyPath: storage].value }
        @inline(__always) set {
            announce(owner, storage)
            owner[keyPath: storage].value = newValue
        }
        @inline(__always) _modify {
            announce(owner, storage)
            yield &owner[keyPath: storage].value
        }
    }

    /// Ends before the write begins, so an observer can still read the old value.
    @inline(__always)
    private static func announce<Owner: ObservableObject>(_ owner: Owner, _ storage: ReferenceWritableKeyPath<Owner, Self>)
    where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        if let publisher = owner[keyPath: storage].publisher { return publisher.send() }
        let publisher = owner.objectWillChange
        owner[keyPath: storage].publisher = publisher
        publisher.send()
    }

    @available(*, unavailable, message: "@Announced works only in a class")
    var wrappedValue: Value { get { fatalError() } set { fatalError() } }
}
