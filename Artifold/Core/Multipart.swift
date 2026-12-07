import Foundation

/// multipart/form-data body; each file's relative path goes in `filename` so folders survive.
struct Multipart {
    let body: Data
    let contentType: String

    init(fields: [String: String], files: [UploadFile]) {
        let boundary = "artifold-\(UUID().uuidString)"
        var d = Data()
        func line(_ s: String) { d.append(Data((s + "\r\n").utf8)) }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(name)\"")
            line("")
            line(value)
        }
        for f in files {
            let safe = f.path.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"files\"; filename=\"\(safe)\"")
            line("Content-Type: application/octet-stream")
            line("")
            d.append(f.data)
            line("")
        }
        line("--\(boundary)--")
        body = d
        contentType = "multipart/form-data; boundary=\(boundary)"
    }
}
