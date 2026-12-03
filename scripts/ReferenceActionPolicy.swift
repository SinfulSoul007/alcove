func referenceCustomButtonMayPress(enabledStatus: Int32, enabledValue: Bool?, supportedPress: Bool, enabledValueAbsent: Bool) -> Bool {
    guard supportedPress else { return false }
    if enabledStatus == 0 { return !enabledValueAbsent && enabledValue == true }
    return [-25200, -25205].contains(enabledStatus) && enabledValueAbsent && enabledValue == nil
}

func referenceOriginalRowMatches(textValues: [String], toggleValues: [Int]) -> Bool {
    let values = Set(textValues.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") })
    return toggleValues == [1] && (values.contains("uBlock Origin 1.77.4 · Developer") ||
        values.contains("uBlock Origin") && values.contains("1.77.4 · Developer"))
}
