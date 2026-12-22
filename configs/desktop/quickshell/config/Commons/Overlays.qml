pragma Singleton
import QtQuick

// the one overlay open: a newly opened one dismisses it, so scrims never stack; a stacked one (the polkit prompt)
// never claims it and stays above it
QtObject {
  property var scrim: null
}
