//
//  FirmwareDownloader.swift
//  ePhone
//
//  URLSession download task with live byte, percentage and MB/s reporting.
//  A short network drop or a temporary server error is retried by itself,
//  with the system's resume data when the server allows it.
//

import Foundation

enum DownloadError: LocalizedError {
    case cancelled
    case invalidURL(String)
    case httpStatus(Int)
    case sourcePage(String)
    case emptyFile
    case cannotStore(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "The download was cancelled."
        case .invalidURL(let value):
            return "The download link is not valid: \(value)"
        case .httpStatus(let code):
            return "The server answered with HTTP \(code)."
        case .sourcePage(let host):
            return "This link opens a web page (\(host)), not a firmware file. Paste a direct link to the .zip, .xz, .img or .tar.gz file."
        case .emptyFile:
            return "The downloaded file is empty."
        case .cannotStore(let detail):
            return "Cannot store the firmware: \(detail)"
        }
    }
}

final class FirmwareDownloader: NSObject, URLSessionDownloadDelegate {
    typealias ProgressHandler = (_ received: Int64, _ expected: Int64, _ bytesPerSecond: Double) -> Void

    private var session: URLSession?
    private var destinationURL: URL?
    private var progressHandler: ProgressHandler?
    private var completionHandler: ((Result<URL, Error>) -> Void)?
    private var finished = false
    private let lock = NSLock()

    /// Original request, kept so a failed download can start again.
    private var request: URLRequest?
    /// Identifier of the task whose callbacks count now. Callbacks from an
    /// older task (the one that just failed) are ignored during a retry.
    private var currentTaskIdentifier: Int?
    /// True when the active task was resumed from data. A resume that the
    /// server rejects is tried again from the first byte.
    private var currentTaskResumed = false
    /// Automatic retries used so far.
    private var retryCount = 0
    private let maxRetries = 4

    private var sampleTime = CFAbsoluteTimeGetCurrent()
    private var sampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    /// Starts a download. The completion closure runs on a background queue.
    func download(from url: URL,
                  to destination: URL,
                  progress: @escaping ProgressHandler,
                  completion: @escaping (Result<URL, Error>) -> Void) {
        lock.lock()
        if finished {
            // cancel() arrived before the download started.
            lock.unlock()
            completion(.failure(DownloadError.cancelled))
            return
        }
        destinationURL = destination
        progressHandler = progress
        completionHandler = completion
        sampleTime = CFAbsoluteTimeGetCurrent()
        sampleBytes = 0
        smoothedSpeed = 0
        retryCount = 0
        currentTaskIdentifier = nil
        currentTaskResumed = false
        lock.unlock()

        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 12
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        var request = URLRequest(url: url)
        request.setValue("ePhone/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.downloadTask(with: request)
        lock.lock()
        if finished {
            lock.unlock()
            session.invalidateAndCancel()
            return
        }
        self.request = request
        self.session = session
        self.currentTaskIdentifier = task.taskIdentifier
        lock.unlock()

        task.resume()
    }

    /// Cancels the download and reports a cancellation error once. Safe to
    /// call from any thread, also before or during download().
    func cancel() {
        lock.lock()
        let session = self.session
        lock.unlock()
        session?.invalidateAndCancel()
        finish(.failure(DownloadError.cancelled))
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let completion = completionHandler
        completionHandler = nil
        progressHandler = nil
        let session = self.session
        self.session = nil
        self.currentTaskIdentifier = nil
        lock.unlock()

        session?.finishTasksAndInvalidate()
        completion?(result)
    }

    /// Reports a failure only when the callback belongs to the task that is
    /// still the current one. Late callbacks from a replaced task are ignored.
    private func failIfCurrent(_ taskIdentifier: Int, error: Error) {
        lock.lock()
        let active = !finished && currentTaskIdentifier == taskIdentifier
        lock.unlock()
        if active {
            finish(.failure(error))
        }
    }

    // MARK: - Retry

    /// True for errors that often go away by themselves: a lost connection,
    /// a timeout, a server that is busy, or a pause in the network.
    private func isTransientNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorTimedOut,
             NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorNotConnectedToInternet,
             NSURLErrorInternationalRoamingOff,
             NSURLErrorCallIsActive,
             NSURLErrorDataNotAllowed,
             NSURLErrorBadServerResponse,
             NSURLErrorZeroByteResource:
            return true
        default:
            return false
        }
    }

    /// True for HTTP status codes that are temporary server or rate limits.
    private func isTransientStatus(_ status: Int) -> Bool {
        status == 408 || status == 429 || (500...599).contains(status)
    }

    /// Tries a failed download again after a short pause. `retryable` is true
    /// for temporary errors (network drops and HTTP 408, 429 and 5xx). Uses
    /// the system's resume data when there is some, so a long file does not
    /// start over. Gives up and reports the last error after `maxRetries`
    /// attempts.
    private func retry(taskIdentifier: Int, resumeData: Data?, retryable: Bool, error: Error) {
        lock.lock()
        guard !finished, currentTaskIdentifier == taskIdentifier else {
            lock.unlock()
            return
        }
        let wasResumed = currentTaskResumed
        let attempt = retryCount + 1
        // A resumed task that the server rejects (for example, an expired
        // link or a byte range it no longer offers) gets a fresh start from
        // the first byte instead of stopping at once.
        guard retryable || wasResumed, attempt <= maxRetries else {
            lock.unlock()
            finish(.failure(error))
            return
        }
        retryCount = attempt
        var preparedResumeData = resumeData
        if wasResumed && !retryable {
            preparedResumeData = nil
        }
        if let data = preparedResumeData, data.isEmpty {
            preparedResumeData = nil
        }
        let nextResumeData = preparedResumeData
        let session = self.session
        let request = self.request
        let delay = min(Double(attempt) * 2.0, 8.0)
        currentTaskIdentifier = nil
        currentTaskResumed = false
        lock.unlock()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            guard !self.finished, let session = session else {
                self.lock.unlock()
                return
            }
            let nextTask: URLSessionDownloadTask?
            var resumed = false
            if let data = nextResumeData {
                nextTask = session.downloadTask(withResumeData: data)
                resumed = true
            } else if let request = request {
                nextTask = session.downloadTask(with: request)
            } else {
                nextTask = nil
            }
            guard let task = nextTask else {
                self.lock.unlock()
                self.finish(.failure(error))
                return
            }
            self.currentTaskIdentifier = task.taskIdentifier
            self.currentTaskResumed = resumed
            self.sampleTime = CFAbsoluteTimeGetCurrent()
            self.sampleBytes = 0
            self.smoothedSpeed = 0
            self.lock.unlock()
            task.resume()
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let active = currentTaskIdentifier == downloadTask.taskIdentifier
        let elapsed = now - sampleTime
        if elapsed >= 0.25 {
            let delta = totalBytesWritten - sampleBytes
            let instant = Double(delta) / elapsed
            smoothedSpeed = smoothedSpeed == 0 ? instant : (smoothedSpeed * 0.65) + (instant * 0.35)
            sampleTime = now
            sampleBytes = totalBytesWritten
        }
        let speed = smoothedSpeed
        let handler = progressHandler
        let done = finished
        lock.unlock()
        // A late progress callback can arrive after finish(), cancel() or a
        // retry already reported the result. Do not move the bar after that.
        if !done && active {
            handler?(totalBytesWritten, totalBytesExpectedToWrite, speed)
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let taskIdentifier = downloadTask.taskIdentifier
        let response = downloadTask.response as? HTTPURLResponse
        if let response = response, !(200...299).contains(response.statusCode) {
            let error = DownloadError.httpStatus(response.statusCode)
            retry(taskIdentifier: taskIdentifier,
                  resumeData: nil,
                  retryable: isTransientStatus(response.statusCode),
                  error: error)
            return
        }

        if let mimeType = response?.mimeType?.lowercased(),
           mimeType.contains("text/html") || mimeType.contains("application/xhtml") {
            let host = downloadTask.originalRequest?.url?.host ?? "vendor"
            failIfCurrent(taskIdentifier, error: DownloadError.sourcePage(host))
            return
        }

        lock.lock()
        let destination = destinationURL
        let active = currentTaskIdentifier == taskIdentifier
        let done = finished
        lock.unlock()
        guard !done, active else { return }
        guard let destination = destination else {
            finish(.failure(DownloadError.cannotStore("the destination is missing")))
            return
        }

        do {
            let values = try location.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size == 0 {
                // Some busy mirrors answer with an empty 200 page. Treat it
                // like a temporary server error and try again.
                retry(taskIdentifier: taskIdentifier,
                      resumeData: nil,
                      retryable: true,
                      error: DownloadError.emptyFile)
                return
            }

            try AppPaths.ensureDirectory(destination.deletingLastPathComponent())
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(DownloadError.cannotStore(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        let taskIdentifier = task.taskIdentifier
        if let error = error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                failIfCurrent(taskIdentifier, error: DownloadError.cancelled)
            } else {
                let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                retry(taskIdentifier: taskIdentifier,
                      resumeData: resumeData,
                      retryable: isTransientNetworkError(error),
                      error: error)
            }
        } else {
            lock.lock()
            let done = finished
            let active = currentTaskIdentifier == taskIdentifier
            lock.unlock()
            // A successful task always calls didFinishDownloadingTo first,
            // which moves the file and calls finish(). Without that call no
            // downloaded file exists, so a stale file at the destination must
            // never count as success.
            guard !done, active else { return }
            finish(.failure(DownloadError.emptyFile))
        }
    }
}
