package dev.storyreader.story_reader

import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.File
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.util.concurrent.Executors

/**
 * Bộ suy luận MarianMT ONNX chạy native trên Android (hỗ trợ cả đồ thị `merged`
 * như MoxhiMT-30 và đồ thị `split` 3 file + `keep_ids` như HachimiMT-60-QT).
 */
class OnnxMtEngine {
    private val executor = Executors.newSingleThreadExecutor()
    private val env: OrtEnvironment by lazy { OrtEnvironment.getEnvironment() }

    private var activeModelId: String? = null
    private var activeModelDir: String? = null
    private var layout: String = "merged"
    private var keepIds: IntArray? = null
    private var numHeads: Int = 8
    private var headDim: Int = 56
    private var startTokenId: Int = 0
    private var eosTokenId: Int = 2

    private var encoderSession: OrtSession? = null
    private var decoderSession: OrtSession? = null
    private var decoderPastSession: OrtSession? = null

    fun executeAsync(block: () -> Any?, onResult: (Any?) -> Unit, onError: (Throwable) -> Unit) {
        executor.execute {
            try {
                onResult(block())
            } catch (t: Throwable) {
                onError(t)
            }
        }
    }

    fun loadModel(args: Map<String, Any?>): Boolean {
        val modelId = args["modelId"] as? String
            ?: throw IllegalArgumentException("Thiếu modelId")
        val modelDir = args["modelDir"] as? String
            ?: throw IllegalArgumentException("Thiếu modelDir")
        val nextLayout = (args["layout"] as? String) ?: "merged"
        val encoderFile = args["encoderFile"] as? String
            ?: throw IllegalArgumentException("Thiếu encoderFile")
        val decoderFile = args["decoderFile"] as? String
            ?: throw IllegalArgumentException("Thiếu decoderFile")
        val decoderPastFile = args["decoderPastFile"] as? String
        @Suppress("UNCHECKED_CAST")
        val rawKeepIds = args["keepIds"] as? List<Number>
        val nextHeads = (args["numHeads"] as? Number)?.toInt() ?: 8
        val nextHeadDim = (args["headDim"] as? Number)?.toInt() ?: 56
        val nextStartId = (args["startTokenId"] as? Number)?.toInt() ?: 0
        val nextEosId = (args["eosTokenId"] as? Number)?.toInt() ?: 2

        if (activeModelId == modelId &&
            activeModelDir == modelDir &&
            encoderSession != null &&
            decoderSession != null &&
            (nextLayout != "split" || decoderPastSession != null)
        ) {
            return true
        }

        closeSessionsInternal()

        val dir = File(modelDir)
        val encPath = File(dir, encoderFile)
        val decPath = File(dir, decoderFile)
        if (!encPath.exists() || !decPath.exists()) {
            throw IllegalStateException("Không tìm thấy file ONNX trong $modelDir")
        }
        val pastPath = if (nextLayout == "split" && decoderPastFile != null) {
            File(dir, decoderPastFile).also {
                if (!it.exists()) {
                    throw IllegalStateException("Thiếu file decoder_with_past: ${it.absolutePath}")
                }
            }
        } else {
            null
        }

        val threads = Runtime.getRuntime().availableProcessors().coerceIn(2, 4)
        val opts = OrtSession.SessionOptions()
        try {
            opts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            opts.setIntraOpNumThreads(threads)
            opts.setInterOpNumThreads(1)
            // Tắt CPU arena để bộ nhớ native trả lại ngay sau mỗi phiên dịch, tránh phình RAM trên máy 3–4GB.
            opts.setCPUArenaAllocator(false)
            encoderSession = env.createSession(encPath.absolutePath, opts)
            decoderSession = env.createSession(decPath.absolutePath, opts)
            decoderPastSession = pastPath?.let { env.createSession(it.absolutePath, opts) }
        } catch (t: Throwable) {
            closeSessionsInternal()
            throw t
        } finally {
            runCatching { opts.close() }
        }

        activeModelId = modelId
        activeModelDir = modelDir
        layout = nextLayout
        keepIds = rawKeepIds?.map { it.toInt() }?.toIntArray()
        numHeads = nextHeads
        headDim = nextHeadDim
        startTokenId = nextStartId
        eosTokenId = nextEosId
        return true
    }

    fun translateBatch(sequences: List<List<Int>>, maxNewTokens: Int): List<List<Int>> {
        if (encoderSession == null || decoderSession == null) {
            throw IllegalStateException("Model ONNX chưa được nạp.")
        }
        val safeMax = maxNewTokens.coerceIn(8, 512)
        val out = ArrayList<List<Int>>(sequences.size)
        for (seq in sequences) {
            if (seq.isEmpty()) {
                out.add(emptyList())
            } else {
                out.add(translateOne(seq, safeMax))
            }
        }
        return out
    }

    fun unloadModel() {
        closeSessionsInternal()
    }

    fun close() {
        runCatching {
            executor.submit { closeSessionsInternal() }.get()
        }
        executor.shutdown()
    }

    private fun closeSessionsInternal() {
        runCatching { decoderPastSession?.close() }
        runCatching { decoderSession?.close() }
        runCatching { encoderSession?.close() }
        decoderPastSession = null
        decoderSession = null
        encoderSession = null
        activeModelId = null
        activeModelDir = null
        keepIds = null
    }

    private fun translateOne(srcIds: List<Int>, maxNewTokens: Int): List<Int> {
        val encSess = encoderSession ?: error("encoderSession null")
        val decSess = decoderSession ?: error("decoderSession null")

        val srcLen = srcIds.size
        val srcIdArray = LongArray(srcLen) { srcIds[it].toLong() }
        val maskArray = LongArray(srcLen) { 1L }
        val srcShape = longArrayOf(1L, srcLen.toLong())

        var srcTensor: OnnxTensor? = null
        var maskTensor: OnnxTensor? = null
        var encHidden: OnnxTensor? = null

        val splitCache = LinkedHashMap<String, OnnxTensor>()
        val mergedDecoderCache = LinkedHashMap<String, OnnxTensor>()
        val mergedEncoderCache = LinkedHashMap<String, OnnxTensor>()

        try {
            srcTensor = OnnxTensor.createTensor(env, LongBuffer.wrap(srcIdArray), srcShape)
            maskTensor = OnnxTensor.createTensor(env, LongBuffer.wrap(maskArray), srcShape)

            val encInputs = LinkedHashMap<String, OnnxTensor>()
            for (name in encSess.inputNames) {
                when (name) {
                    "input_ids" -> encInputs[name] = srcTensor
                    "attention_mask" -> encInputs[name] = maskTensor
                }
            }
            verifyRequiredInputs(encSess, encInputs)
            val encResult = encSess.run(encInputs)
            encHidden = encResult.get(0) as OnnxTensor
            // Đóng mọi output phụ của encoder (nếu có) ngoại trừ hidden states.
            for (i in 1 until encResult.size()) {
                runCatching { (encResult.get(i) as? OnnxTensor)?.close() }
            }

            return if (layout == "split") {
                decodeSplit(
                    decSess = decSess,
                    decPastSess = decoderPastSession ?: error("decoderPastSession null"),
                    encHidden = encHidden,
                    maskTensor = maskTensor,
                    cache = splitCache,
                    maxNewTokens = maxNewTokens,
                )
            } else {
                decodeMerged(
                    decSess = decSess,
                    encHidden = encHidden,
                    maskTensor = maskTensor,
                    decoderCache = mergedDecoderCache,
                    encoderCache = mergedEncoderCache,
                    maxNewTokens = maxNewTokens,
                )
            }
        } finally {
            for (t in splitCache.values) runCatching { t.close() }
            for (t in mergedDecoderCache.values) runCatching { t.close() }
            for (t in mergedEncoderCache.values) runCatching { t.close() }
            runCatching { encHidden?.close() }
            runCatching { maskTensor?.close() }
            runCatching { srcTensor?.close() }
        }
    }

    private fun decodeSplit(
        decSess: OrtSession,
        decPastSess: OrtSession,
        encHidden: OnnxTensor,
        maskTensor: OnnxTensor,
        cache: MutableMap<String, OnnxTensor>,
        maxNewTokens: Int,
    ): List<Int> {
        val generated = ArrayList<Int>()
        val decOutNames = decSess.outputNames.toList()
        val pastOutNames = decPastSess.outputNames.toList()

        // Bước 0: chưa có KV cache.
        var stepIds = longTensor1x1(startTokenId.toLong())
        var nextToken: Int
        try {
            val inputs = LinkedHashMap<String, OnnxTensor>()
            for (name in decSess.inputNames) {
                when (name) {
                    "input_ids", "decoder_input_ids" -> inputs[name] = stepIds
                    "encoder_hidden_states" -> inputs[name] = encHidden
                    "encoder_attention_mask" -> inputs[name] = maskTensor
                }
            }
            verifyRequiredInputs(decSess, inputs)
            val result = decSess.run(inputs)
            val logitsTensor = result.get(0) as OnnxTensor
            nextToken = try {
                argmaxLogits(logitsTensor, keepIds)
            } finally {
                runCatching { logitsTensor.close() }
            }
            for (idx in 1 until result.size()) {
                val outName = decOutNames.getOrNull(idx) ?: continue
                val tensor = result.get(idx) as? OnnxTensor ?: continue
                val pastName = outName.replaceFirst("present.", "past_key_values.")
                cache[pastName] = tensor
            }
        } finally {
            runCatching { stepIds.close() }
        }

        if (nextToken == eosTokenId) return generated
        generated.add(nextToken)

        // Các bước tiếp theo: dùng decoder_with_past_model.onnx + KV cache.
        for (step in 1 until maxNewTokens) {
            if (isStuckInLoop(generated)) break
            stepIds = longTensor1x1(nextToken.toLong())
            try {
                val inputs = LinkedHashMap<String, OnnxTensor>()
                for (name in decPastSess.inputNames) {
                    when (name) {
                        "input_ids", "decoder_input_ids" -> inputs[name] = stepIds
                        "encoder_hidden_states" -> inputs[name] = encHidden
                        "encoder_attention_mask" -> inputs[name] = maskTensor
                        else -> cache[name]?.let { inputs[name] = it }
                    }
                }
                verifyRequiredInputs(decPastSess, inputs)
                val result = decPastSess.run(inputs)
                val logitsTensor = result.get(0) as OnnxTensor
                nextToken = try {
                    argmaxLogits(logitsTensor, keepIds)
                } finally {
                    runCatching { logitsTensor.close() }
                }
                for (idx in 1 until result.size()) {
                    val outName = pastOutNames.getOrNull(idx) ?: continue
                    val tensor = result.get(idx) as? OnnxTensor ?: continue
                    val pastName = outName.replaceFirst("present.", "past_key_values.")
                    val prev = cache[pastName]
                    cache[pastName] = tensor
                    if (prev != null && prev !== tensor) {
                        runCatching { prev.close() }
                    }
                }
            } finally {
                runCatching { stepIds.close() }
            }

            if (nextToken == eosTokenId) break
            generated.add(nextToken)
        }
        return generated
    }

    private fun decodeMerged(
        decSess: OrtSession,
        encHidden: OnnxTensor,
        maskTensor: OnnxTensor,
        decoderCache: MutableMap<String, OnnxTensor>,
        encoderCache: MutableMap<String, OnnxTensor>,
        maxNewTokens: Int,
    ): List<Int> {
        val generated = ArrayList<Int>()
        val decOutNames = decSess.outputNames.toList()
        val decInNames = decSess.inputNames.toList()

        // Bước 0: use_cache_branch = false + past_key_values rỗng.
        var stepIds = longTensor1x1(startTokenId.toLong())
        var useCacheFalse: OnnxTensor? = null
        val dummyPast = ArrayList<OnnxTensor>()
        var nextToken: Int
        try {
            useCacheFalse = OnnxTensor.createTensor(env, booleanArrayOf(false))
            val inputs = LinkedHashMap<String, OnnxTensor>()
            for (name in decInNames) {
                when {
                    name == "input_ids" || name == "decoder_input_ids" -> inputs[name] = stepIds
                    name == "encoder_hidden_states" -> inputs[name] = encHidden
                    name == "encoder_attention_mask" -> inputs[name] = maskTensor
                    name == "use_cache_branch" -> inputs[name] = useCacheFalse
                    name.startsWith("past_key_values.") -> {
                        val empty = OnnxTensor.createTensor(
                            env,
                            FloatBuffer.allocate(0),
                            longArrayOf(1L, numHeads.toLong(), 0L, headDim.toLong()),
                        )
                        dummyPast.add(empty)
                        inputs[name] = empty
                    }
                }
            }
            verifyRequiredInputs(decSess, inputs)
            val result = decSess.run(inputs)
            val logitsTensor = result.get(0) as OnnxTensor
            nextToken = try {
                argmaxLogits(logitsTensor, keepIds)
            } finally {
                runCatching { logitsTensor.close() }
            }
            for (idx in 1 until result.size()) {
                val outName = decOutNames.getOrNull(idx) ?: continue
                val tensor = result.get(idx) as? OnnxTensor ?: continue
                val pastName = outName.replaceFirst("present.", "past_key_values.")
                if (pastName.contains(".encoder.")) {
                    encoderCache[pastName] = tensor
                } else {
                    decoderCache[pastName] = tensor
                }
            }
        } finally {
            for (t in dummyPast) runCatching { t.close() }
            runCatching { useCacheFalse?.close() }
            runCatching { stepIds.close() }
        }

        if (nextToken == eosTokenId) return generated
        generated.add(nextToken)

        // Bước t >= 1: use_cache_branch = true, giữ encoderCache cố định và xoay vòng decoderCache.
        val useCacheTrue = OnnxTensor.createTensor(env, booleanArrayOf(true))
        try {
            for (step in 1 until maxNewTokens) {
                if (isStuckInLoop(generated)) break
                stepIds = longTensor1x1(nextToken.toLong())
                try {
                    val inputs = LinkedHashMap<String, OnnxTensor>()
                    for (name in decInNames) {
                        when {
                            name == "input_ids" || name == "decoder_input_ids" -> inputs[name] = stepIds
                            name == "encoder_hidden_states" -> inputs[name] = encHidden
                            name == "encoder_attention_mask" -> inputs[name] = maskTensor
                            name == "use_cache_branch" -> inputs[name] = useCacheTrue
                            encoderCache.containsKey(name) -> inputs[name] = encoderCache[name]!!
                            decoderCache.containsKey(name) -> inputs[name] = decoderCache[name]!!
                        }
                    }
                    verifyRequiredInputs(decSess, inputs)
                    val result = decSess.run(inputs)
                    val logitsTensor = result.get(0) as OnnxTensor
                    nextToken = try {
                        argmaxLogits(logitsTensor, keepIds)
                    } finally {
                        runCatching { logitsTensor.close() }
                    }
                    for (idx in 1 until result.size()) {
                        val outName = decOutNames.getOrNull(idx) ?: continue
                        val tensor = result.get(idx) as? OnnxTensor ?: continue
                        val pastName = outName.replaceFirst("present.", "past_key_values.")
                        if (pastName.contains(".encoder.")) {
                            // Giữ encoderCache từ bước 0, đóng bản sao dư của nhánh true (nếu khác tham chiếu).
                            if (encoderCache[pastName] !== tensor) {
                                runCatching { tensor.close() }
                            }
                        } else {
                            val prev = decoderCache[pastName]
                            decoderCache[pastName] = tensor
                            if (prev != null && prev !== tensor) {
                                runCatching { prev.close() }
                            }
                        }
                    }
                } finally {
                    runCatching { stepIds.close() }
                }

                if (nextToken == eosTokenId) break
                generated.add(nextToken)
            }
        } finally {
            runCatching { useCacheTrue.close() }
        }
        return generated
    }

    private fun verifyRequiredInputs(session: OrtSession, provided: Map<String, OnnxTensor>) {
        if (provided.size == session.inputNames.size) return
        val missing = session.inputNames.filterNot { provided.containsKey(it) }
        if (missing.isNotEmpty()) {
            throw IllegalStateException("Đồ thị ONNX thiếu input bắt buộc: $missing")
        }
    }

    private fun longTensor1x1(value: Long): OnnxTensor =
        OnnxTensor.createTensor(env, LongBuffer.wrap(longArrayOf(value)), longArrayOf(1L, 1L))

    private fun argmaxLogits(tensor: OnnxTensor, trimKeepIds: IntArray?): Int {
        val info = tensor.info
        val shape = info.shape
        val total = shape.fold(1L) { acc, d -> acc * d }.toInt()
        val vocab = shape.last().toInt()
        val start = (total - vocab).coerceAtLeast(0)

        var bestIdx = 0
        var bestVal = Float.NEGATIVE_INFINITY

        when (info.type) {
            OnnxJavaType.FLOAT -> {
                val buf = tensor.floatBuffer.duplicate()
                buf.position(start)
                for (i in 0 until vocab) {
                    val v = buf.get()
                    if (v > bestVal) {
                        bestVal = v
                        bestIdx = i
                    }
                }
            }
            OnnxJavaType.FLOAT16 -> {
                val buf = tensor.shortBuffer.duplicate()
                buf.position(start)
                for (i in 0 until vocab) {
                    val v = halfToFloat(buf.get().toInt() and 0xFFFF)
                    if (v > bestVal) {
                        bestVal = v
                        bestIdx = i
                    }
                }
            }
            OnnxJavaType.BFLOAT16 -> {
                val buf = tensor.shortBuffer.duplicate()
                buf.position(start)
                for (i in 0 until vocab) {
                    val bits = (buf.get().toInt() and 0xFFFF) shl 16
                    val v = java.lang.Float.intBitsToFloat(bits)
                    if (v > bestVal) {
                        bestVal = v
                        bestIdx = i
                    }
                }
            }
            else -> throw IllegalStateException("Kiểu logits không hỗ trợ: ${info.type}")
        }

        return if (trimKeepIds != null && bestIdx < trimKeepIds.size) {
            trimKeepIds[bestIdx]
        } else {
            bestIdx
        }
    }

    private fun halfToFloat(hbits: Int): Float {
        var mant = hbits and 0x03FF
        var exp = hbits and 0x7C00
        if (exp == 0x7C00) {
            exp = 0x3FC00
        } else if (exp != 0) {
            exp += 0x1C000
            if (mant == 0 && exp > 0x1C400) {
                return java.lang.Float.intBitsToFloat(
                    ((hbits and 0x8000) shl 16) or (exp shl 13) or 0x3FF,
                )
            }
        } else if (mant != 0) {
            exp = 0x1C400
            do {
                mant = mant shl 1
                exp -= 0x400
            } while ((mant and 0x400) == 0)
            mant = mant and 0x3FF
        }
        return java.lang.Float.intBitsToFloat(
            ((hbits and 0x8000) shl 16) or ((exp or mant) shl 13),
        )
    }

    private fun isStuckInLoop(ids: List<Int>): Boolean {
        val n = ids.size
        if (n >= 12) {
            val last = ids[n - 1]
            var same = true
            for (k in 2..12) {
                if (ids[n - k] != last) {
                    same = false
                    break
                }
            }
            if (same) return true
        }
        if (n >= 12) {
            // 3-gram lặp 4 lần liên tiếp.
            val a = ids[n - 3]
            val b = ids[n - 2]
            val c = ids[n - 1]
            var triRepeat = true
            for (rep in 1..3) {
                val base = n - 3 * (rep + 1)
                if (ids[base] != a || ids[base + 1] != b || ids[base + 2] != c) {
                    triRepeat = false
                    break
                }
            }
            if (triRepeat) return true
        }
        return false
    }
}
