import Foundation

enum TranslationError: LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case emptyResponse
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "URL dịch không hợp lệ"
        case .httpStatus(let code):
            return "Google Dịch trả về HTTP \(code)"
        case .emptyResponse:
            return "Kết quả dịch trống"
        case .invalidPayload:
            return "Không đọc được dữ liệu từ Google Dịch"
        }
    }
}

final class TranslationService {
    static let shared = TranslationService()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    func translate(
        text: String,
        targetLanguage: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion(.failure(TranslationError.emptyResponse))
            return
        }

        requestPrimary(text: trimmed, targetLanguage: targetLanguage) { [weak self] primaryResult in
            switch primaryResult {
            case .success(let translated):
                completion(.success(translated))
            case .failure:
                self?.requestFallback(text: trimmed, targetLanguage: targetLanguage) { fallbackResult in
                    switch fallbackResult {
                    case .success(let translated):
                        completion(.success(translated))
                    case .failure:
                        completion(primaryResult)
                    }
                }
            }
        }
    }

    private func requestPrimary(
        text: String,
        targetLanguage: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }

        guard let url = components?.url else {
            completion(.failure(TranslationError.invalidURL))
            return
        }

        sendGetRequest(url: url) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let data):
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
                      let sentences = root.first as? [Any] else {
                    completion(.failure(TranslationError.invalidPayload))
                    return
                }

                let translated = sentences
                    .compactMap { ($0 as? [Any])?.first as? String }
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                guard !translated.isEmpty else {
                    completion(.failure(TranslationError.emptyResponse))
                    return
                }
                completion(.success(translated))
            }
        }
    }

    private func requestFallback(
        text: String,
        targetLanguage: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        var components = URLComponents(string: "https://clients5.google.com/translate_a/t")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLanguage),
            URLQueryItem(name: "q", value: text)
        ]
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }

        guard let url = components?.url else {
            completion(.failure(TranslationError.invalidURL))
            return
        }

        sendGetRequest(url: url) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let data):
                guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
                    completion(.failure(TranslationError.invalidPayload))
                    return
                }

                let translated: String
                if let nested = root as? [[Any]] {
                    translated = nested.compactMap { $0.first as? String }.joined()
                } else if let flat = root as? [String] {
                    translated = flat.first ?? ""
                } else {
                    translated = ""
                }

                let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else {
                    completion(.failure(TranslationError.emptyResponse))
                    return
                }
                completion(.success(cleaned))
            }
        }
    }

    private func sendGetRequest(
        url: URL,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpMethod = "GET"
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                completion(.failure(TranslationError.invalidPayload))
                return
            }

            guard (200..<300).contains(httpResponse.statusCode) else {
                completion(.failure(TranslationError.httpStatus(httpResponse.statusCode)))
                return
            }

            guard let data, !data.isEmpty else {
                completion(.failure(TranslationError.emptyResponse))
                return
            }

            completion(.success(data))
        }
        task.resume()
    }
}
