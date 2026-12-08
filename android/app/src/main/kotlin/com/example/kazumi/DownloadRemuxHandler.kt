package com.example.kazumi

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class DownloadRemuxHandler(private val channel: MethodChannel) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.predidit.kazumi/download_remux"
    }

    private class Job(val id: String, val input: File, val output: File, val result: MethodChannel.Result) {
        val cancelled = AtomicBoolean(false)
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val jobs = ConcurrentHashMap<String, Job>()
    private var disposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "remux" -> {
                val id = call.argument<String>("id")
                val input = call.argument<String>("input")
                val output = call.argument<String>("output")
                if (disposed || id.isNullOrBlank() || input.isNullOrBlank() || output.isNullOrBlank()) {
                    result.error("INVALID_ARGUMENT", "需要任务编号和本地输入输出路径", null)
                    return
                }
                val source = File(input)
                val target = File(output)
                if (!source.isAbsolute || !target.isAbsolute ||
                    source.extension.lowercase() != "m3u8" || target.extension.lowercase() != "mp4") {
                    result.error("INVALID_ARGUMENT", "输入必须是本地播放列表，输出必须是 MP4 临时文件", null)
                    return
                }
                val job = Job(id, source, target, result)
                if (jobs.putIfAbsent(id, job) != null) {
                    result.error("BUSY", "该任务正在转换", null)
                    return
                }
                worker.execute { run(job) }
            }
            "cancel" -> {
                val job = call.argument<String>("id")?.let { jobs[it] }
                job?.cancelled?.set(true)
                result.success(job != null)
            }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        disposed = true
        jobs.values.forEach { it.cancelled.set(true) }
        // Queued jobs settle their results and clean only their own output.
        worker.shutdown()
        channel.setMethodCallHandler(null)
    }

    private fun run(job: Job) {
        try {
            val summary = LocalHlsRemuxer.remux(job.input, job.output,
                { job.cancelled.get() }, { fraction ->
                    main.post {
                        if (!disposed && !job.cancelled.get() && jobs[job.id] === job) {
                            channel.invokeMethod("progress", mapOf("id" to job.id, "progress" to fraction))
                        }
                    }
                },
                { done, total ->
                    main.post {
                        if (!disposed && !job.cancelled.get() && jobs[job.id] === job) {
                            channel.invokeMethod("segments", mapOf("id" to job.id, "done" to done, "total" to total))
                        }
                    }
                })
            main.post {
                jobs.remove(job.id, job)
                if (job.cancelled.get()) {
                    // The core returned successfully, so this file belongs to this job.
                    job.output.delete()
                    job.result.error("CANCELLED", "转换已取消", null)
                } else {
                    job.result.success(mapOf("durationMs" to summary.durationMs,
                        "videoTracks" to summary.videoTracks, "audioTracks" to summary.audioTracks))
                }
            }
        } catch (error: Exception) {
            main.post {
                jobs.remove(job.id, job)
                job.result.error(if (job.cancelled.get()) "CANCELLED" else "REMUX_FAILED",
                    if (job.cancelled.get()) "转换已取消" else error.message ?: "转换失败", null)
            }
        }
    }
}
