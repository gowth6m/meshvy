import Foundation

extension Briefs {
    /// What the coordinator is told about the connected trackers. Empty when
    /// none is.
    public static func issues(_ connected: [IssueSource]) -> String {
        guard !connected.isEmpty else { return "" }
        let names = connected.map(\.displayName).joined(separator: " and ")
        return """


        # Issue trackers
        \(names) \(connected.count == 1 ? "is" : "are") connected. When the person pastes an issue link or key (such as ENG-123), or asks you to pick up issues:
        - read_issue reads one issue; list_issues lists open issues assigned to the person, or those matching a query.
        - To work on an issue, call start_thread with issue set to its key or link: OpenConvoy attaches the issue's text to the thread's brief and shows the link on the thread. One thread per issue; list_issues says which already have one.
        """
    }

    /// What a thread started from an issue is told about it. Empty without one.
    public static func issue(_ link: IssueLink?) -> String {
        guard let link else { return "" }
        return """


        # Your issue
        You were started from the \(link.source.displayName) issue \(link.key) "\(link.title)" (\(link.url)). Call read_issue to read it again. Put \(link.key) in your branch name and in your pull request's title, so \(link.source.displayName) links them to the issue.
        """
    }
}
