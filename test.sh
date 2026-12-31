#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build
swiftc -swift-version 5 -parse-as-library Sources/{Store,Home,Practice,Oxford,Youdao,Selection,Press,PointOCR}.swift Tests/Smoke.swift -o .build/Smoke
.build/Smoke
swiftc -swift-version 5 -parse-as-library Sources/{Store,Home,Practice,Oxford,Youdao,Selection,Press,PointOCR}.swift Tests/PointRecognition.swift -o .build/PointRecognition
.build/PointRecognition
