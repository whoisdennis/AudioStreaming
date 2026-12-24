//
//  Created by Dimitrios Chatzieleftheriou on 26/05/2020.
//  Copyright © 2020 Decimal. All rights reserved.
//

import Foundation
import OSLog

/// Provides a `URLCredential` in response to a client-certificate authentication challenge,
/// or `nil` to fall back to the system's default handling. Used to support mutual TLS (mTLS)
/// against servers that sit behind a client-certificate-authenticated proxy.
public typealias ClientCertificateProvider = (URLAuthenticationChallenge) -> URLCredential?

/// Decides what happens to an HTTP redirect of one of the player's requests: the task that was redirected, the
/// redirect response and the request the session proposes to send next. Return that request (or an altered copy,
/// for example without headers that belong to the first server alone) to follow the redirect, or `nil` to refuse
/// it; the task then ends with the redirect response itself, which the player reports as `NetworkError.serverError`.
/// Called on the session's delegate queue for every request of the player: probe, stream, seek, reconnect,
/// MP4 restructure and queued entries.
public typealias RedirectHandler = @Sendable (URLSessionTask, HTTPURLResponse, URLRequest) -> URLRequest?

final class NetworkSessionDelegate: NSObject, URLSessionDataDelegate {
    weak var taskProvider: StreamTaskProvider?
    var clientCertificateProvider: ClientCertificateProvider?
    var redirectHandler: RedirectHandler?

    func stream(for task: URLSessionTask) -> NetworkDataStream? {
        guard let taskProvider = taskProvider else {
            // This can happen during session cleanup when callbacks are still in flight
            Logger.debug("taskProvider is nil - likely during session cleanup", category: .generic)
            return nil
        }
        return taskProvider.dataStream(for: task)
    }

    func urlSession(_: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive data: Data)
    {
        guard let stream = stream(for: dataTask) else {
            return
        }
        stream.didReceive(data: data,
                          response: dataTask.response as? HTTPURLResponse)
    }

    func urlSession(_: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?)
    {
        guard let stream = stream(for: task) else {
            return
        }
        stream.didComplete(with: error, response: task.response as? HTTPURLResponse)
    }

    func urlSession(_: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void)
    {
        guard let stream = stream(for: dataTask) else {
            return
        }
        stream.didReceive(response: response as? HTTPURLResponse)
        completionHandler(.allow)
    }

    func urlSession(_: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void)
    {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              let credential = clientCertificateProvider?(challenge)
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, credential)
    }

    func urlSession(_: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void)
    {
        guard let redirectHandler else {
            completionHandler(request)
            return
        }
        completionHandler(redirectHandler(task, response, request))
    }
}
