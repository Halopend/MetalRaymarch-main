import Foundation
import Network
import CoreMIDI
import Observation

enum CyclePacket {
    static func osc(_ data: Data) -> SIMD3<Float>? {
        let header = Array("/threshold/cycle".utf8) + [0,0,0,0]
        let bytes = Array(data)
        guard bytes.starts(with: header) else { return nil }
        let single = bytes.count == 28 && bytes[20..<24].elementsEqual([44,102,0,0])
        guard single || (bytes.count == 40 && bytes[20..<28].elementsEqual([44,102,102,102,0,0,0,0])) else { return nil }
        var result = SIMD3<Float>.zero
        for i in 0..<3 {
            let offset = single ? 24 : 28 + 4*i
            let f = Float(bitPattern: bytes[offset..<offset+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard f.isFinite else { return nil }
            result[i] = min(1, max(-1, f))
        }
        return result
    }

    static func midi(_ list: UnsafePointer<MIDIEventList>) -> SIMD3<Int32> {
        var cc = SIMD3<Int32>(repeating: -1)
        MIDIEventListForEachEvent(list, { context, _, msg in
            guard msg.type == .channelVoice1, msg.channelVoice1.status == .controlChange else { return }
            let change = msg.channelVoice1.controlChange
            guard (16...18).contains(change.index) else { return }
            context?.assumingMemoryBound(to: SIMD3<Int32>.self).pointee[Int(change.index)-16] = Int32(change.data)
        }, &cc)
        return cc
    }
}

@MainActor @Observable
final class CycleInputs {
    private let settings: RenderSettings
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var client = MIDIClientRef()
    private var midi = SIMD3<Float>.zero
    private var generation = 0
    var message = ""
    var midiOn: Bool { client != 0 }
    var oscOn: Bool { listener != nil }

    init(settings: RenderSettings) { self.settings = settings }

    func setMIDI(_ on: Bool) {
        generation += 1
        if client != 0 { MIDIClientDispose(client); client = 0 }
        midi = .zero
        settings.receiveCycleInput(.midi, value: midi)
        message = ""
        guard on else { return }
        let token = generation
        var endpoint = MIDIEndpointRef()
        let receive: MIDIReceiveBlock = { [weak self] list, _ in
            let cc = CyclePacket.midi(list)
            guard cc != SIMD3<Int32>(repeating: -1) else { return }
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                for i in 0..<3 where cc[i] >= 0 {
                    self.midi[i] = Float(cc[i]) / 63.5 - 1
                }
                self.settings.receiveCycleInput(.midi, value: self.midi)
            }
        }
        var handle = MIDIClientRef()
        guard MIDIClientCreateWithBlock("Threshold" as CFString, &handle, nil) == noErr,
              MIDIDestinationCreateWithProtocol(handle, "Threshold Cycling" as CFString, ._1_0, &endpoint, receive) == noErr else {
            if handle != 0 { MIDIClientDispose(handle) }
            message = "Could not open MIDI input."
            return
        }
        client = handle
    }

    func setOSC(_ on: Bool) {
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        listener?.cancel()
        listener = nil
        message = ""
        settings.receiveCycleInput(.osc, value: .zero)
        guard on else { return }
        do {
            let options = NWParameters.udp
            options.requiredInterfaceType = .loopback
            options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 9000)
            let server = try NWListener(using: options)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                if case .failed(let error) = state {
                    Task { @MainActor in
                        guard let self, let server, self.listener === server else { return }
                        self.setOSC(false)
                        self.message = error.localizedDescription
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { connection.cancel(); return }
                    let id = ObjectIdentifier(connection)
                    self.connections[id] = connection
                    connection.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .failed, .cancelled:
                            Task { @MainActor in self?.connections[id] = nil }
                        default: break
                        }
                    }
                    connection.start(queue: .main)
                    self.read(connection, server)
                }
            }
            server.start(queue: .main)
        } catch { message = error.localizedDescription }
    }

    private func read(_ connection: NWConnection, _ server: NWListener) {
        connection.receiveMessage { [weak self, weak server] data, _, _, error in
            Task { @MainActor in
                guard let self, let server, self.listener === server, error == nil else { connection.cancel(); return }
                if let data, let vector = CyclePacket.osc(data) {
                    self.settings.receiveCycleInput(.osc, value: vector)
                }
                self.read(connection, server)
            }
        }
    }
}
