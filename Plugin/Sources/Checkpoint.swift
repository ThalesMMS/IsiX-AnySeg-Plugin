//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.


#if arch(arm64)
import Foundation
import AnySegEngine

/// Only an immutable, public model URL is requested. No viewer data crosses this boundary.
actor Checkpoint {
    func prepare() async throws -> URL {
        let manager = FileManager.default
        let base = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: true)
        #if OSIRIX
        let folder = base.appendingPathComponent("OsiriX/AnySeg", isDirectory: true)
        #else
        let folder = base.appendingPathComponent("IsiX/AnySeg", isDirectory: true)
        #endif
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(AnySegEngine.fileName)
        if let data = try? Data(contentsOf: file), (try? AnySegEngine.verify(data)) != nil {
            return file
        }
        try Task.checkCancellation()
        let source = "https://huggingface.co/MedMLX/medsam2-mlx/resolve/"
            + AnySegEngine.revision + "/" + AnySegEngine.fileName
        guard let url = URL(string: source) else { throw SegmentationError.invalidModel }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 900
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (temporary, response) = try await session.download(from: url)
        defer { try? manager.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https",
              try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == AnySegEngine.byteCount
        else { throw SegmentationError.invalidModel }
        let bytes = try Data(contentsOf: temporary)
        try AnySegEngine.verify(bytes)
        try Task.checkCancellation()
        try bytes.write(to: file, options: .atomic)
        return file
    }
}
#endif
