import UIKit

public extension VisitProposal {
    var context: Navigation.Context {
        properties.context
    }

    var presentation: Navigation.Presentation {
        properties.presentation
    }

    var modalStyle: Navigation.ModalStyle {
        properties.modalStyle
    }

    var modalPresentation: Navigation.ModalPresentation {
        properties.modalPresentation
    }

    var pullToRefreshEnabled: Bool {
        properties.pullToRefreshEnabled
    }

    var modalDismissGestureEnabled: Bool {
        properties.modalDismissGestureEnabled
    }

    var modalDimming: Bool {
        properties.modalDimming
    }

    var viewController: String {
        properties.viewController
    }

    var animated: Bool {
        properties.animated
    }

    var isRedirect: Bool {
        options.response?.redirected == true
    }

    internal var isHistoricalLocation: Bool {
        properties.historicalLocation
    }

    /// The page a recede means to land on, when the server names one:
    /// `/recede_historical_location?to=/plants`.
    internal var recedeDestination: URL? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "to" })?.value,
            !value.isEmpty else { return nil }

        return URL(string: value, relativeTo: url)?.absoluteURL
    }
}

extension URL {
    /// Whether two URLs are one page by their path alone: a list keeps its
    /// filters in the query, and a redirect to it may carry others or none.
    func isSamePath(as other: URL) -> Bool {
        func normalized(_ path: String) -> String {
            let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            return trimmed.isEmpty ? "/" : trimmed
        }
        return normalized(path) == normalized(other.path)
    }
}
