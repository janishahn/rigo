// The files of our Cohere Transcribe 2 conversion, as `tools/cohere-coreml` writes them, with their sizes.

extension ModelFiles {
    static let cohere2Repository = "j-m-h/cohere-transcribe-2-coreml"
    static let cohere2Commit = "22161162bdb5d3ff7ac7fb923ad43411d1af9c72"

    static func cohere2Files(_ folder: String) -> [(String, Int)] {
        folder == "2b" ? twoB : nano
    }

    private static let twoB: [(String, Int)] = [
        ("2b/2b_c0_0-12.mlmodelc/analytics/coremldata.bin", 243),
        ("2b/2b_c0_0-12.mlmodelc/coremldata.bin", 207),
        ("2b/2b_c0_0-12.mlmodelc/model.mil", 508_341),
        ("2b/2b_c0_0-12.mlmodelc/weights/weight.bin", 517_209_962),
        ("2b/2b_c1_12-24.mlmodelc/analytics/coremldata.bin", 243),
        ("2b/2b_c1_12-24.mlmodelc/coremldata.bin", 171),
        ("2b/2b_c1_12-24.mlmodelc/model.mil", 494_220),
        ("2b/2b_c1_12-24.mlmodelc/weights/weight.bin", 492_628_736),
        ("2b/2b_c2_24-36.mlmodelc/analytics/coremldata.bin", 243),
        ("2b/2b_c2_24-36.mlmodelc/coremldata.bin", 231),
        ("2b/2b_c2_24-36.mlmodelc/model.mil", 546_858),
        ("2b/2b_c2_24-36.mlmodelc/weights/weight.bin", 494_715_136),
        ("2b/2b_c3_36-48.mlmodelc/analytics/coremldata.bin", 243),
        ("2b/2b_c3_36-48.mlmodelc/coremldata.bin", 177),
        ("2b/2b_c3_36-48.mlmodelc/model.mil", 497_776),
        ("2b/2b_c3_36-48.mlmodelc/weights/weight.bin", 493_944_832),
        ("2b/config.json", 1_938),
        ("2b/decoder.safetensors", 302_068_600),
        ("2b/tokenizer.json", 1_816_684),
    ]
    private static let nano: [(String, Int)] = [
        ("nano/config.json", 1_936),
        ("nano/decoder.safetensors", 167_812_656),
        ("nano/nano_fp16.mlmodelc/analytics/coremldata.bin", 243),
        ("nano/nano_fp16.mlmodelc/coremldata.bin", 246),
        ("nano/nano_fp16.mlmodelc/model.mil", 995_557),
        ("nano/nano_fp16.mlmodelc/weights/weight.bin", 744_240_320),
        ("nano/tokenizer.json", 1_816_684),
    ]
}
