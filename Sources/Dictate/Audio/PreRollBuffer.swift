/// Fixed-size ring of the most recent samples heard before the speech gate opens,
/// so the first syllable is kept without shifting an array on every audio callback.
struct PreRollBuffer: Sendable {
    let capacity: Int
    private var storage: [Float]
    private var start = 0
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(0, capacity)
        storage = [Float](repeating: 0, count: self.capacity)
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard capacity > 0, !samples.isEmpty else { return }
        var input = samples
        if input.count >= capacity {
            input = UnsafeBufferPointer(rebasing: input[(input.count - capacity)...])
            start = 0
            count = 0
        }
        for sample in input {
            if count < capacity {
                storage[(start + count) % capacity] = sample
                count += 1
            } else {
                storage[start] = sample
                start = (start + 1) % capacity
            }
        }
    }

    /// Appends the buffered samples to `output` in arrival order and empties the ring.
    mutating func drain(into output: inout [Float]) {
        guard count > 0 else { return }
        let firstEnd = min(start + count, capacity)
        output.append(contentsOf: storage[start..<firstEnd])
        let wrapped = count - (firstEnd - start)
        if wrapped > 0 {
            output.append(contentsOf: storage[0..<wrapped])
        }
        removeAll()
    }

    mutating func removeAll() {
        start = 0
        count = 0
    }
}

/// When to retry opening the microphone after the audio configuration changes
/// (a device connects, Bluetooth switches profile, the sample rate changes).
enum AudioRestartPolicy {
    /// Wait this long for a burst of configuration notifications to settle.
    static let debounce: Duration = .milliseconds(150)
    /// Delay before each restart attempt. A Bluetooth headset can report a 0 Hz
    /// format for a moment while it switches profile, so a few retries cover ~1 s.
    static let attemptDelays: [Duration] = [.zero, .milliseconds(200), .milliseconds(250), .milliseconds(300), .milliseconds(300)]

    /// The device to reopen: the selected one if it is still connected, otherwise the system default (nil).
    static func deviceToReopen<ID>(selectedUID: String?, available: [(uid: String, id: ID)]) -> ID? {
        guard let selectedUID else { return nil }
        return available.first { $0.uid == selectedUID }?.id
    }
}
