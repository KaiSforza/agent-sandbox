# IP address helpers. Load with `overlay use ./ip.nu` and unload with `overlay hide ip`.

# Normalize an IPv4 or IPv6 literal without resolving hostnames.
#
# Accept URL-style numeric IPv4 forms, bracketed IPv6 and IPv6 zone identifiers.
# Return an unbracketed address, preserving the zone. Invalid literals raise an error.
@example "Expand a short IPv4 address" { parse-ip '127.1' } --result '127.0.0.1'
@example "Compress IPv6 and remove brackets" {
    parse-ip '[2001:0DB8:0:0:0:0:0:1]'
} --result '2001:db8::1'
@example "Preserve the interface name" { parse-ip 'FE80::1%en0' } --result 'fe80::1%en0'
export def parse-ip [
    address: string # IP literal without a port or CIDR prefix.
]: nothing -> string {
    let invalid = {
        msg: "Invalid IP address"
        labels: [{span: (metadata $address).span, text: "expected an IPv4 or IPv6 literal"}]
        help: "Use an address such as 192.0.2.1 or 2001:db8::1 (IPv6), without a port or CIDR prefix."
    }
    if ($address | str contains ':') {
        let literal = $address | str replace --regex '^\[(.+)\]$' '$1'
        if $literal !~ '^[0-9a-fA-F:.]+(%[a-zA-Z0-9_.~-]+)?$' {
            error make $invalid
        }
        # The URL parser validates IPv6 but does not accept a zone inside brackets.
        let parts = $literal | split row '%'
        let host = try { $"http://[($parts.0)]" | url parse | get host } catch {
            error make $invalid
        }
        let ip = $host | str replace --all --regex '^\[|\]$' ''
        if ($parts | length) == 2 { $"($ip)%($parts.1)" } else { $ip }
    } else {
        # Limit input to a literal so URL syntax cannot introduce a path or userinfo.
        if $address !~ '^[0-9a-fA-FxX.]+$' { error make $invalid }
        let ip = try { $"http://($address)" | url parse | get host } catch {
            error make $invalid
        }
        if $ip !~ '^[0-9]+(\.[0-9]+){3}$' { error make $invalid }
        $ip
    }
}

# Match canonical 127/8, ::1 and IPv4-mapped 127/8 addresses.
def loopback-address [ip: string]: nothing -> bool {
    $ip == '::1' or ($ip | str starts-with '127.') or $ip =~ '^::ffff:7f[0-9a-f]{2}:'
}

# Test an IP literal for loopback. Names, wildcard addresses and invalid input return false.
@example "Recognize mapped IPv4 loopback" {
    is-loopback '::ffff:127.0.0.1'
} --result true
@example "Distinguish wildcard from loopback" { is-loopback '::' } --result false
export def is-loopback [
    address: string # IPv4 or IPv6 literal.
]: nothing -> bool {
    let ip = try { parse-ip $address | split row '%' | first } catch { return false }
    loopback-address $ip
}

# Recognize localhost names, loopback and unspecified addresses without DNS.
# Private network addresses are not necessarily on this machine.
@example "Recognize a localhost subdomain" { is-local-host 'dev.localhost.' } --result true
@example "Recognize a wildcard listener" { is-local-host '[::]' } --result true
@example "Treat a LAN address as remote" { is-local-host '192.168.1.1' } --result false
export def is-local-host [
    host: string # Hostname or IP literal, without a scheme or port.
]: nothing -> bool {
    if $host =~ '(?i)^([a-z0-9_-]+\.)*localhost\.?$' { return true }
    let ip = try { parse-ip $host | split row '%' | first } catch { return false }
    (loopback-address $ip) or $ip in ['0.0.0.0' '::' '::ffff:0:0']
}
