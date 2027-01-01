//
//  UploadProgress.swift
//  Arya
//
//  Progress of Update Plex / Update Silo, image by image. The upload routes
//  answer with one JSON object per line (NDJSON) while the upload runs:
//
//    {"event":"preparing"}                          removing the Overlay label
//    {"event":"start","taskId":"..."}               this image is being sent
//    {"event":"result","result":{taskId, displayName, success, error?}}
//    {"event":"done","completed":n,"failed":n,"overlayRemoved":bool}
//
//  "done" is always the last line, so a client that does not get it knows the
//  connection was cut. The upload itself does not depend on the client: if
//  the browser goes away, the remaining images are still sent.
//

import Vapor

struct UploadEvent: Content, Sendable {
    enum Kind: String, Codable, Sendable { case preparing, start, result, done }

    let event: Kind
    var taskId: String? = nil
    var result: PlexUploadResultDTO? = nil
    var completed: Int? = nil
    var failed: Int? = nil
    var overlayRemoved: Bool? = nil
}

/// Sends events to the browser, counts results, and goes quiet (rather than
/// failing the upload) once the browser is no longer there.
actor UploadReporter {
    private let writer: any AsyncBodyStreamWriter
    private let encoder = JSONEncoder()
    private var connected = true
    private(set) var completed = 0
    private(set) var failed = 0

    init(writer: any AsyncBodyStreamWriter) { self.writer = writer }

    func preparing() async { await send(UploadEvent(event: .preparing)) }

    func start(_ taskId: String) async { await send(UploadEvent(event: .start, taskId: taskId)) }

    func result(_ result: PlexUploadResultDTO) async {
        if result.success { completed += 1 } else { failed += 1 }
        await send(UploadEvent(event: .result, result: result))
    }

    func done(overlayRemoved: Bool) async {
        await send(UploadEvent(event: .done, completed: completed, failed: failed, overlayRemoved: overlayRemoved))
    }

    private func send(_ event: UploadEvent) async {
        guard connected, var line = try? encoder.encode(event) else { return }
        line.append(0x0A)
        do {
            try await writer.write(.buffer(ByteBuffer(data: line)))
        } catch {
            connected = false
        }
    }
}

enum UploadProgressResponse {
    /// A response whose lines are written by `work` as the upload goes on.
    static func make(_ work: @escaping @Sendable (UploadReporter) async -> Void) -> Response {
        let response = Response(status: .ok, body: .init(managedAsyncStream: { writer in
            await work(UploadReporter(writer: writer))
        }))
        response.headers.replaceOrAdd(name: .contentType, value: "application/x-ndjson; charset=utf-8")
        response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
        // nginx would otherwise hold the lines back until the end.
        response.headers.replaceOrAdd(name: "X-Accel-Buffering", value: "no")
        return response
    }
}
