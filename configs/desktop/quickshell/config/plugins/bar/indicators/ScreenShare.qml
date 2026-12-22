import QtQuick

PrivacyIndicator {
  label: "Sharing screen"
  text: "\u{f1483}"
  devices: videoSources.filter(n => isScreencast(n))
}
