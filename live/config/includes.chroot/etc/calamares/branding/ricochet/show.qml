/* Install slideshow for Ricochet OS (Calamares slideshow API 2). */
import QtQuick 2.15
import calamares.slideshow 1.0

Presentation {
    id: presentation

    Timer {
        interval: 9000
        running: presentation.activatedInCalamares
        repeat: true
        onTriggered: presentation.goToNextSlide()
    }

    Rectangle { anchors.fill: parent; color: "#06080d"; z: -1 }

    Slide {
        Image { source: "slide1.png"; anchors.fill: parent; fillMode: Image.PreserveAspectFit; smooth: true }
    }
    Slide {
        Image { source: "slide2.png"; anchors.fill: parent; fillMode: Image.PreserveAspectFit; smooth: true }
    }
    Slide {
        Image { source: "slide3.png"; anchors.fill: parent; fillMode: Image.PreserveAspectFit; smooth: true }
    }

    function onActivate() { presentation.currentSlide = 0; }
    function onLeave() { }
}
