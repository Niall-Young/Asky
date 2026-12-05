import Foundation
import TextRecognition

// Short-lived OCR worker: Vision's recognition models live only in this process and are
// released when it exits, keeping the long-running Asky process small.
exit(OCRHelperProtocol.runHelper(paths: Array(CommandLine.arguments.dropFirst())))
