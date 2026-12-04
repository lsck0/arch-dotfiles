export const WIFI_TYPE = "802-11-wireless"

# NM's saved wifi profiles with their ssid; by uuid, as a profile's name need not be its ssid.
export def wifi-profiles []: nothing -> table<uuid: string, ssid: string> {
    ^nmcli -g TYPE,UUID connection show
        | lines
        | where $it starts-with $"($WIFI_TYPE):"
        | each {|row|
            let uuid = $row | split row ":" | last
            # unescaped (-g escapes ':' and '\'), and only the newline trimmed: an ssid may start or end with a space
            {uuid: $uuid, ssid: (^nmcli --escape no -g $"($WIFI_TYPE).ssid" connection show uuid $uuid | str trim --right --char "\n")}
        }
}
