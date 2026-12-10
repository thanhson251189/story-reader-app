package dev.storyreader.story_reader

import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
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

    private class RefTensor(val tensor: OnnxTensor) {
        private var refs: Int = 1

        fun retain(): RefTensor {
            refs++
            return this
        }

        fun release() {
            refs--
            if (refs <= 0) {
                runCatching { tensor.close() }
            }
        }
    }

    private class ActiveBeam(
        val tokens: List<Int>,
        val score: Double,
        val selfCache: Map<String, RefTensor>,
    )

    private class FinishedBeam(
        val tokens: List<Int>,
        val normalizedScore: Double,
    )

    private class StepCandidate(
        val tokens: List<Int>,
        val score: Double,
        val isEos: Boolean,
        val selfCache: Map<String, RefTensor>?,
    )

    fun translateBatch(
        sequences: List<List<Int>>,
        maxNewTokens: Int,
        beamWidth: Int = 3,
    ): List<List<Int>> {
        if (encoderSession == null || decoderSession == null) {
            throw IllegalStateException("Model ONNX chưa được nạp.")
        }
        val safeMax = maxNewTokens.coerceIn(8, 512)
        val safeBeam = beamWidth.coerceIn(1, 4)
        val out = ArrayList<List<Int>>(sequences.size)
        for (seq in sequences) {
            if (seq.isEmpty()) {
                out.add(emptyList())
            } else {
                out.add(translateOne(seq, safeMax, safeBeam))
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

    private fun translateOne(
        srcIds: List<Int>,
        maxNewTokens: Int,
        beamWidth: Int,
    ): List<Int> {
        val encSess = encoderSession ?: error("encoderSession null")
        val decSess = decoderSession ?: error("decoderSession null")

        val srcLen = srcIds.size
        val srcIdArray = LongArray(srcLen) { srcIds[it].toLong() }
        val maskArray = LongArray(srcLen) { 1L }
        val srcShape = longArrayOf(1L, srcLen.toLong())

        var srcTensor: OnnxTensor? = null
        var maskTensor: OnnxTensor? = null
        var encHidden: OnnxTensor? = null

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

            val isSplit = layout == "split"
            val decPastSess = if (isSplit) {
                decoderPastSession ?: error("decoderPastSession null")
            } else {
                decSess
            }
            return runBeamSearch(
                decSess = decSess,
                decPastSess = decPastSess,
                encHidden = encHidden,
                maskTensor = maskTensor,
                isSplit = isSplit,
                srcLen = srcLen,
                maxNewTokens = maxNewTokens,
                beamWidth = beamWidth,
            )
        } finally {
            runCatching { encHidden?.close() }
            runCatching { maskTensor?.close() }
            runCatching { srcTensor?.close() }
        }
    }

    private fun runBeamSearch(
        decSess: OrtSession,
        decPastSess: OrtSession,
        encHidden: OnnxTensor,
        maskTensor: OnnxTensor,
        isSplit: Boolean,
        srcLen: Int,
        maxNewTokens: Int,
        beamWidth: Int,
    ): List<Int> {
        val encoderCache = LinkedHashMap<String, OnnxTensor>()
        var active = ArrayList<ActiveBeam>()
        val finished = ArrayList<FinishedBeam>()
        var useCacheTrue: OnnxTensor? = null

        try {
            // Bước 0: chạy 1 lần từ startTokenId để sinh encoderCache + step0SelfCache.
            val (step0Logits, step0SelfCache) = runStep0(
                decSess = decSess,
                encHidden = encHidden,
                maskTensor = maskTensor,
                isSplit = isSplit,
                encoderCache = encoderCache,
            )
            try {
                val top0 = selectTopNextTokens(
                    logits = step0Logits,
                    generated = emptyList(),
                    trimKeepIds = keepIds,
                    k = beamWidth,
                    step = 0,
                    srcLen = srcLen,
                )
                for ((tok, lp) in top0) {
                    if (tok == eosTokenId) {
                        finished.add(FinishedBeam(emptyList(), normalizedScore(lp, 0)))
                    } else {
                        val retained = LinkedHashMap<String, RefTensor>(step0SelfCache.size)
                        for ((k, v) in step0SelfCache) {
                            retained[k] = v.retain()
                        }
                        active.add(ActiveBeam(listOf(tok), lp, retained))
                    }
                }
            } finally {
                for (ref in step0SelfCache.values) ref.release()
            }

            if (active.isEmpty()) {
                return finished.maxByOrNull { it.normalizedScore }?.tokens ?: emptyList()
            }

            if (!isSplit) {
                useCacheTrue = OnnxTensor.createTensor(env, booleanArrayOf(true))
            }

            for (step in 1 until maxNewTokens) {
                if (active.isEmpty()) break

                val candidates = ArrayList<StepCandidate>(active.size * beamWidth)
                val stepNewCaches = ArrayList<Map<String, RefTensor>>(active.size)

                try {
                    for (beam in active) {
                        if (isStuckInLoop(beam.tokens)) {
                            finished.add(
                                FinishedBeam(
                                    beam.tokens,
                                    normalizedScore(beam.score, beam.tokens.size),
                                ),
                            )
                            continue
                        }

                        val (logits, newSelfCache) = runStepN(
                            sess = decPastSess,
                            lastToken = beam.tokens.last(),
                            encHidden = encHidden,
                            maskTensor = maskTensor,
                            isSplit = isSplit,
                            useCacheTrue = useCacheTrue,
                            encoderCache = encoderCache,
                            selfCache = beam.selfCache,
                        )
                        stepNewCaches.add(newSelfCache)

                        val topNext = selectTopNextTokens(
                            logits = logits,
                            generated = beam.tokens,
                            trimKeepIds = keepIds,
                            k = beamWidth,
                            step = step,
                            srcLen = srcLen,
                        )
                        for ((tok, lp) in topNext) {
                            val isEos = tok == eosTokenId
                            val nextTokens = if (isEos) beam.tokens else beam.tokens + tok
                            candidates.add(
                                StepCandidate(
                                    tokens = nextTokens,
                                    score = beam.score + lp,
                                    isEos = isEos,
                                    selfCache = if (isEos) null else newSelfCache,
                                ),
                            )
                        }
                    }

                    if (candidates.isEmpty()) break

                    candidates.sortByDescending { it.score }
                    val nextActive = ArrayList<ActiveBeam>(beamWidth)
                    val searchLimit = (beamWidth * 2).coerceAtMost(candidates.size)
                    for (idx in 0 until candidates.size) {
                        val cand = candidates[idx]
                        if (cand.isEos) {
                            if (idx < searchLimit) {
                                finished.add(
                                    FinishedBeam(
                                        cand.tokens,
                                        normalizedScore(cand.score, cand.tokens.size),
                                    ),
                                )
                            }
                            continue
                        }
                        if (nextActive.size < beamWidth) {
                            val cache = cand.selfCache!!
                            val retained = LinkedHashMap<String, RefTensor>(cache.size)
                            for ((k, v) in cache) {
                                retained[k] = v.retain()
                            }
                            nextActive.add(ActiveBeam(cand.tokens, cand.score, retained))
                            if (nextActive.size >= beamWidth && idx + 1 >= searchLimit) {
                                break
                            }
                        } else if (idx + 1 >= searchLimit) {
                            break
                        }
                    }

                    for (oldBeam in active) {
                        for (ref in oldBeam.selfCache.values) ref.release()
                    }
                    active = nextActive

                    // Dừng sớm khi đủ beam hoàn chỉnh có điểm chuẩn hoá vượt trần beam đang mở.
                    if (finished.size >= beamWidth && active.isNotEmpty()) {
                        val bestFin = finished.maxOf { it.normalizedScore }
                        val bestOpenUpper = normalizedScore(active.first().score, step + 1)
                        if (bestFin >= bestOpenUpper) break
                    } else if (finished.size >= beamWidth && active.isEmpty()) {
                        break
                    }
                } finally {
                    for (cache in stepNewCaches) {
                        for (ref in cache.values) ref.release()
                    }
                }
            }

            for (beam in active) {
                finished.add(
                    FinishedBeam(
                        beam.tokens,
                        normalizedScore(beam.score, beam.tokens.size),
                    ),
                )
            }
            return finished.maxByOrNull { it.normalizedScore }?.tokens ?: emptyList()
        } finally {
            for (beam in active) {
                for (ref in beam.selfCache.values) ref.release()
            }
            for (t in encoderCache.values) runCatching { t.close() }
            runCatching { useCacheTrue?.close() }
        }
    }

    private fun runStep0(
        decSess: OrtSession,
        encHidden: OnnxTensor,
        maskTensor: OnnxTensor,
        isSplit: Boolean,
        encoderCache: MutableMap<String, OnnxTensor>,
    ): Pair<FloatArray, Map<String, RefTensor>> {
        val decOutNames = decSess.outputNames.toList()
        val decInNames = decSess.inputNames.toList()
        val stepIds = longTensor1x1(startTokenId.toLong())
        var useCacheFalse: OnnxTensor? = null
        val dummyPast = ArrayList<OnnxTensor>()
        val selfCache = LinkedHashMap<String, RefTensor>()

        try {
            if (!isSplit) {
                useCacheFalse = OnnxTensor.createTensor(env, booleanArrayOf(false))
            }
            val inputs = LinkedHashMap<String, OnnxTensor>()
            for (name in decInNames) {
                when {
                    name == "input_ids" || name == "decoder_input_ids" -> inputs[name] = stepIds
                    name == "encoder_hidden_states" -> inputs[name] = encHidden
                    name == "encoder_attention_mask" -> inputs[name] = maskTensor
                    !isSplit && name == "use_cache_branch" -> inputs[name] = useCacheFalse!!
                    !isSplit && name.startsWith("past_key_values.") -> {
                        val expectedType = (decSess.inputInfo[name]?.info as? TensorInfo)?.type
                        val shape = longArrayOf(1L, numHeads.toLong(), 0L, headDim.toLong())
                        val empty = if (expectedType == OnnxJavaType.FLOAT16 || expectedType == OnnxJavaType.BFLOAT16) {
                            OnnxTensor.createTensor(
                                env,
                                ByteBuffer.allocateDirect(0).order(ByteOrder.nativeOrder()),
                                shape,
                                expectedType,
                            )
                        } else {
                            OnnxTensor.createTensor(env, FloatBuffer.allocate(0), shape)
                        }
                        dummyPast.add(empty)
                        inputs[name] = empty
                    }
                }
            }
            verifyRequiredInputs(decSess, inputs)
            val result = decSess.run(inputs)
            val logitsTensor = result.get(0) as OnnxTensor
            val logits = try {
                extractLogits(logitsTensor)
            } finally {
                runCatching { logitsTensor.close() }
            }
            for (idx in 1 until result.size()) {
                val outName = decOutNames.getOrNull(idx) ?: continue
                val tensor = result.get(idx) as? OnnxTensor ?: continue
                val pastName = outName.replaceFirst("present.", "past_key_values.")
                if (isEncoderPastName(pastName)) {
                    encoderCache[pastName] = tensor
                } else {
                    selfCache[pastName] = RefTensor(tensor)
                }
            }
            return Pair(logits, selfCache)
        } catch (t: Throwable) {
            for (ref in selfCache.values) ref.release()
            throw t
        } finally {
            for (t in dummyPast) runCatching { t.close() }
            runCatching { useCacheFalse?.close() }
            runCatching { stepIds.close() }
        }
    }

    private fun runStepN(
        sess: OrtSession,
        lastToken: Int,
        encHidden: OnnxTensor,
        maskTensor: OnnxTensor,
        isSplit: Boolean,
        useCacheTrue: OnnxTensor?,
        encoderCache: Map<String, OnnxTensor>,
        selfCache: Map<String, RefTensor>,
    ): Pair<FloatArray, Map<String, RefTensor>> {
        val outNames = sess.outputNames.toList()
        val inNames = sess.inputNames.toList()
        val stepIds = longTensor1x1(lastToken.toLong())
        val nextSelfCache = LinkedHashMap<String, RefTensor>()

        try {
            val inputs = LinkedHashMap<String, OnnxTensor>()
            for (name in inNames) {
                when {
                    name == "input_ids" || name == "decoder_input_ids" -> inputs[name] = stepIds
                    name == "encoder_hidden_states" -> inputs[name] = encHidden
                    name == "encoder_attention_mask" -> inputs[name] = maskTensor
                    !isSplit && name == "use_cache_branch" -> inputs[name] = useCacheTrue!!
                    encoderCache.containsKey(name) -> inputs[name] = encoderCache[name]!!
                    selfCache.containsKey(name) -> inputs[name] = selfCache[name]!!.tensor
                }
            }
            verifyRequiredInputs(sess, inputs)
            val result = sess.run(inputs)
            val logitsTensor = result.get(0) as OnnxTensor
            val logits = try {
                extractLogits(logitsTensor)
            } finally {
                runCatching { logitsTensor.close() }
            }
            for (idx in 1 until result.size()) {
                val outName = outNames.getOrNull(idx) ?: continue
                val tensor = result.get(idx) as? OnnxTensor ?: continue
                val pastName = outName.replaceFirst("present.", "past_key_values.")
                if (isEncoderPastName(pastName)) {
                    if (encoderCache[pastName] !== tensor) {
                        runCatching { tensor.close() }
                    }
                } else {
                    nextSelfCache[pastName] = RefTensor(tensor)
                }
            }
            return Pair(logits, nextSelfCache)
        } catch (t: Throwable) {
            for (ref in nextSelfCache.values) ref.release()
            throw t
        } finally {
            runCatching { stepIds.close() }
        }
    }

    private fun isEncoderPastName(pastName: String): Boolean =
        pastName.contains(".encoder.") || pastName.contains(".cross_")

    private fun normalizedScore(score: Double, len: Int): Double =
        score / Math.pow((len + 5.0) / 6.0, 0.7)

    private fun verifyRequiredInputs(session: OrtSession, provided: Map<String, OnnxTensor>) {
        if (provided.size == session.inputNames.size) return
        val missing = session.inputNames.filterNot { provided.containsKey(it) }
        if (missing.isNotEmpty()) {
            throw IllegalStateException("Đồ thị ONNX thiếu input bắt buộc: $missing")
        }
    }

    private fun longTensor1x1(value: Long): OnnxTensor =
        OnnxTensor.createTensor(env, LongBuffer.wrap(longArrayOf(value)), longArrayOf(1L, 1L))

    private fun extractLogits(tensor: OnnxTensor): FloatArray {
        val info = tensor.info
        val shape = info.shape
        val total = shape.fold(1L) { acc, d -> acc * d }.toInt()
        val vocab = shape.last().toInt()
        val start = (total - vocab).coerceAtLeast(0)
        val out = FloatArray(vocab)

        when (info.type) {
            OnnxJavaType.FLOAT -> {
                val buf = tensor.floatBuffer.duplicate()
                buf.position(start)
                buf.get(out, 0, vocab)
            }
            OnnxJavaType.FLOAT16 -> {
                val buf = tensor.shortBuffer.duplicate()
                buf.position(start)
                for (i in 0 until vocab) {
                    out[i] = halfToFloat(buf.get().toInt() and 0xFFFF)
                }
            }
            OnnxJavaType.BFLOAT16 -> {
                val buf = tensor.shortBuffer.duplicate()
                buf.position(start)
                for (i in 0 until vocab) {
                    val bits = (buf.get().toInt() and 0xFFFF) shl 16
                    out[i] = java.lang.Float.intBitsToFloat(bits)
                }
            }
            else -> throw IllegalStateException("Kiểu logits không hỗ trợ: ${info.type}")
        }
        return out
    }

    private fun selectTopNextTokens(
        logits: FloatArray,
        generated: List<Int>,
        trimKeepIds: IntArray?,
        k: Int,
        step: Int,
        srcLen: Int,
    ): List<Pair<Int, Double>> {
        val vocab = logits.size
        if (vocab == 0 || k <= 0) return emptyList()

        // 1. Chống kết thúc rỗng ngay bước đầu nếu câu nguồn có nội dung.
        if (step == 0 && srcLen > 2) {
            for (i in 0 until vocab) {
                val fullId = mapVocabIndex(i, trimKeepIds)
                if (fullId == eosTokenId) {
                    logits[i] = -1e9f
                    break
                }
            }
        }

        // 2. Chặn lặp 3-gram (no_repeat_ngram_size = 3) và giảm phạt lặp quá gắt
        // với các hư từ/dấu câu ngắn hay xuất hiện tự nhiên trong tiếng Việt.
        val bannedNgram = HashSet<Int>()
        val tokenCounts = HashMap<Int, Int>(generated.size)
        val windowStart = (generated.size - 24).coerceAtLeast(0)
        for (i in windowStart until generated.size) {
            val tok = generated[i]
            if (tok > 3 && tok != eosTokenId) {
                tokenCounts[tok] = (tokenCounts[tok] ?: 0) + 1
            }
        }
        val n = generated.size
        if (n >= 2) {
            val prev2 = generated[n - 2]
            val prev1 = generated[n - 1]
            for (i in 0..(n - 3)) {
                if (generated[i] == prev2 && generated[i + 1] == prev1) {
                    bannedNgram.add(generated[i + 2])
                }
            }
        }

        if (bannedNgram.isNotEmpty() || tokenCounts.isNotEmpty()) {
            for (i in 0 until vocab) {
                val v = logits[i]
                if (v <= -1e8f) continue
                val fullId = mapVocabIndex(i, trimKeepIds)
                if (fullId != eosTokenId && bannedNgram.contains(fullId)) {
                    logits[i] = -1e9f
                    continue
                }
                val cnt = tokenCounts[fullId] ?: 0
                if (cnt >= 2) {
                    val penalty = if (cnt >= 4) 1.18f else 1.08f
                    logits[i] = if (v > 0f) v / penalty else v * penalty
                }
            }
        }

        // 3. Log-softmax ổn định số học.
        var maxVal = Float.NEGATIVE_INFINITY
        for (i in 0 until vocab) {
            val v = logits[i]
            if (v > maxVal) maxVal = v
        }
        var sumExp = 0.0
        for (i in 0 until vocab) {
            val diff = (logits[i] - maxVal).toDouble()
            if (diff > -40.0) {
                sumExp += Math.exp(diff)
            }
        }
        val logSumExp = maxVal.toDouble() + Math.log(sumExp.coerceAtLeast(1e-30))

        // 4. Chọn top-K chỉ số cao nhất bằng mảng kích thước k (tránh sort toàn bộ vocab).
        val topK = k.coerceAtMost(vocab)
        val bestIdx = IntArray(topK) { -1 }
        val bestRaw = FloatArray(topK) { Float.NEGATIVE_INFINITY }

        for (i in 0 until vocab) {
            val v = logits[i]
            if (v <= bestRaw[topK - 1]) continue
            var insertAt = topK - 1
            while (insertAt > 0 && v > bestRaw[insertAt - 1]) {
                bestRaw[insertAt] = bestRaw[insertAt - 1]
                bestIdx[insertAt] = bestIdx[insertAt - 1]
                insertAt--
            }
            bestRaw[insertAt] = v
            bestIdx[insertAt] = i
        }

        val out = ArrayList<Pair<Int, Double>>(topK)
        for (pos in 0 until topK) {
            val idx = bestIdx[pos]
            if (idx < 0) break
            out.add(Pair(mapVocabIndex(idx, trimKeepIds), bestRaw[pos].toDouble() - logSumExp))
        }
        return out
    }

    private fun mapVocabIndex(idx: Int, trimKeepIds: IntArray?): Int =
        if (trimKeepIds != null && idx < trimKeepIds.size) trimKeepIds[idx] else idx

    private fun halfToFloat(hbits: Int): Float {
        val sign = (hbits and 0x8000) shl 16
        val exp = (hbits ushr 10) and 0x1F
        val mant = hbits and 0x03FF
        if (exp == 0) {
            if (mant == 0) return java.lang.Float.intBitsToFloat(sign)
            var m = mant
            var e = 113
            while ((m and 0x0400) == 0) {
                m = m shl 1
                e--
            }
            return java.lang.Float.intBitsToFloat(sign or (e shl 23) or ((m and 0x03FF) shl 13))
        }
        if (exp == 0x1F) {
            val nanMant = if (mant != 0) (mant shl 13) or 0x400000 else 0
            return java.lang.Float.intBitsToFloat(sign or (0xFF shl 23) or nanMant)
        }
        return java.lang.Float.intBitsToFloat(sign or ((exp + 112) shl 23) or (mant shl 13))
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
        // Chặn chu kỳ lặp 2-gram (4 lần) hoặc 3-gram (4 lần) liên tiếp.
        if (n >= 8) {
            val a = ids[n - 2]
            val b = ids[n - 1]
            var biRepeat = true
            for (rep in 1..3) {
                val base = n - 2 * (rep + 1)
                if (ids[base] != a || ids[base + 1] != b) {
                    biRepeat = false
                    break
                }
            }
            if (biRepeat) return true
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
