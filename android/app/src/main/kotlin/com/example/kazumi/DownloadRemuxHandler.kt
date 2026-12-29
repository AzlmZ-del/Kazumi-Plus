package com.example.kazumi

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class DownloadRemuxHandler(private val channel: MethodChannel) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.predidit.kazumi/download_remux"
        private const val TAG = "DownloadRemuxHandler"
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
                    source.extension.lowercase() != "m3u8" || !target.name.endsWith(".partial.mp4")) {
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
        worker.shutdown()
        channel.setMethodCallHandler(null)
    }

    private fun event(job: Job, method: String, values: Map<String, Any>) {
        main.post {
            if (!disposed && !job.cancelled.get() && jobs[job.id] === job) {
                channel.invokeMethod(method, values + ("id" to job.id))
            }
        }
    }

    private fun run(job: Job) {
        var stage = "remuxing"
        try {
            event(job, "stage", mapOf("stage" to stage))
            val result = LocalHlsRemuxer.remux(job.input, job.output,
                { job.cancelled.get() }, { event(job, "progress", mapOf("progress" to it)) },
                { done, total -> event(job, "segments", mapOf("done" to done, "total" to total)) },
                {
                    stage = "validating"
                    event(job, "stage", mapOf("stage" to stage))
                })
            main.post {
                jobs.remove(job.id, job)
                if (job.cancelled.get()) {
                    job.output.delete()
                    if (!disposed) job.result.error("CANCELLED", "转换已取消", null)
                } else if (!disposed) {
                    job.result.success(mapOf("durationMs" to result.durationMs,
                        "videoTracks" to result.videoTracks, "audioTracks" to result.audioTracks))
                }
            }
        } catch (error: Throwable) {
            val message = error.message?.take(400) ?: error.javaClass.simpleName
            val metadata = "stage=$stage availableBytes=${job.output.parentFile?.usableSpace}"
            val details = if (job.cancelled.get()) null else "$metadata\n${Log.getStackTraceString(error)}"
            if (details != null) Log.e(TAG, metadata, error)
            main.post {
                jobs.remove(job.id, job)
                if (disposed) return@post
                if (job.cancelled.get()) job.result.error("CANCELLED", "转换已取消", null)
                else job.result.error("REMUX_FAILED", message, details)
            }
        }
    }
}
