# Style a test label unless NO_COLOR is set to a nonempty value.
@category testing
@example "Format a passing result" { styled green_bold PASS }
@example "Keep a label plain when colors are disabled" {
    NO_COLOR=1 styled red_bold FAIL
} --result "FAIL"
export def styled [
    color: string # Nushell ANSI style name, such as green_bold.
    text: string  # Label to display.
]: nothing -> string {
    if ($env.NO_COLOR? | is-not-empty) { return $text }
    $"(ansi $color)($text)(ansi reset)"
}

# Highlight failures only when at least one test failed.
@category testing
@example "Summarize six tests with one failure" { print-summary 6 1 }
export def print-summary [
    total: int  # Number of tests run.
    failed: int # Number of unsuccessful tests.
]: nothing -> nothing {
    let summary = styled cyan_bold $"($total) tests"
    let passed = styled green_bold $"($total - $failed) passed"
    let failures = if $failed > 0 { styled red_bold $"($failed) failed" } else { "0 failed" }
    print $"\n($summary): ($passed), ($failures)"
}
