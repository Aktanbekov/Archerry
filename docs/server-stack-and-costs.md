# Archerry server stack and analysis cost model

Prepared September 18, 2026. Currency: USD. Proposed deployment region: Google Cloud `us-central1` (Iowa).

This is a proposed architecture and a planning estimate, not a deployed system or a measured cloud benchmark. The repository currently contains a Python/OpenCV desktop and command-line tracker, tests, and sample media. The API, mobile application, queue, and cloud deployment described below still need implementation.

For the baseline below, estimated variable cost per analysis is approximately **$0.0025 for a 10-second video, $0.0126 for a 1-minute video, and $0.0608 for a 5-minute video**. These are approximately 0.25, 1.26, and 6.08 US cents. They cover one successful analysis, temporary input storage, a small result download, and a modest API/database/queue allowance. They exclude taxes, free-tier discounts, fixed operating expenses, and development.

| Component | Proposed technology | Purpose |
| --- | --- | --- |
| iPhone application | SwiftUI, AVFoundation, Photos picker | Record/import a video, trim it, upload it, and display results over the local original. |
| Identity | Firebase Authentication | Associate each analysis with its owner. Start with email or supported federated sign-in; SMS authentication has separate costs. |
| API | Python, FastAPI, Pydantic, Uvicorn on a Cloud Run service | Authenticate users, issue upload access, accept analysis requests, and return status/result locations. Use request-based billing and zero minimum instances. |
| Video storage | Google Cloud Storage, regional Standard bucket in `us-central1` | Receive uploads directly from the phone through short-lived upload authorization. Keep input files temporary. |
| Dispatch queue | Google Cloud Tasks | Reliably deliver a small job-start request to an authenticated dispatcher. Do not put video bytes in queue messages. |
| Dispatcher | Short handler in the API service | Start an asynchronous Cloud Run Job and record its execution ID. Use a durable job ID/lease so repeat delivery cannot analyze a video twice concurrently. Reconcile uncertain launch attempts. |
| Analysis worker | Docker Linux container running Python, headless OpenCV, NumPy, FFmpeg/ffprobe | Validate the media, decode frames, run the existing tracker, and save results. Package dependencies reproducibly. |
| Worker hosting | Cloud Run Jobs | Initially allocate 2 vCPUs and 2 GiB RAM, one video per execution, no GPU. Configure a 60-minute timeout, bounded retries, and application-level limits on active executions. |
| Job records | Firestore, regional database | Store ownership, upload references, queued/running/completed/failed state, progress, algorithm version, execution ID, and result reference. |
| Results | JSON in Cloud Storage; compact metadata in Firestore | Return shot timing, landing coordinates, confidence, and eventually trajectory points. Avoid rendering and downloading another video unless requested. |
| Build and operations | Docker, Artifact Registry, CI, Cloud Logging/Monitoring | Version releases, run regression tests, deploy containers, and monitor failures, runtime, memory, and spending. |

The server worker would initially invoke the existing script in headless mode with an input file and a JSON report path. Its core operations are optical flow, image warping, background subtraction, contour analysis, trajectory fitting, and impact confirmation. The current code does not require a GPU, a paid AI API, or model inference charges.

The currently verified local environment is Python 3.14.7, OpenCV 5.0.0, and NumPy 2.5.3. These versions document the tested development environment, not a validated Linux production image. Select and lock compatible Linux packages, including the headless OpenCV package, and rerun the regression and video checks inside the container.

The existing report already exports shot timings, confidence, and landing coordinates. It does **not** yet export complete per-frame trajectories for the mobile overlay. That output needs extending, with explicit coordinate references and timestamps. Progress updates and the cloud job lifecycle also need implementing. The native UI should preserve the difference between a visually supported landing and an estimated landing.

The proposed request sequence is:

1. The app obtains an analysis ID and upload authorization from the API.
2. The phone uploads its video directly to the regional storage bucket. Upload time occurs before the analysis worker is started.
3. The API verifies the completed object and queues the job-start request.
4. The dispatcher launches a worker; the phone can disconnect while the job runs.
5. The worker validates duration, dimensions, codec, frame rate, orientation, and timestamps. It processes the frames and saves JSON, then updates job status.
6. The app reads status and downloads the result. It draws the overlay using its local original video.
7. A cleanup process removes temporary inputs. Lifecycle rules provide backup cleanup, but are not an exact deletion-time guarantee.

Google documents [signed upload/download URLs](https://docs.cloud.google.com/storage/docs/access-control/signed-urls) and [Cloud Run Jobs](https://docs.cloud.google.com/run/docs/create-jobs). Jobs have a default ten-minute task timeout, which is too short for the five-minute baseline here; configure a longer timeout. [Job timeout documentation](https://docs.cloud.google.com/run/docs/configuring/task-timeout).

The performance evidence is a local run of `11.mp4`, at 1080 x 1920, 30 FPS, 161 frames (5.367 seconds). With stabilization enabled, full working resolution, and no annotated output video, it took **23.85 seconds elapsed** and approximately **33.99 CPU-seconds** (32.77 user + 1.22 system). The earlier test run also completed all 84 unit tests successfully. A passing test suite does not establish detection accuracy on arbitrary footage.

The elapsed/video ratio was about 4.44. For planning, this document assumes **5 seconds of worker processing per second of video**, plus **10 seconds per execution** for startup, input download, validation, and saving results. This assumption has not been measured on a two-vCPU cloud worker. A longer clip may contain different amounts of camera movement, failed detections, and impact searches, so linear extrapolation is only an approximation.

Baseline assumptions:

| Input or deployment setting | Assumption |
| --- | --- |
| Video dimensions | 1920 x 1080 or 1080 x 1920 |
| Video frame rate | 30 FPS; every frame analyzed |
| Working resolution | Full input resolution |
| Input bitrate | 12 megabits/second, including a rounded allowance for container/audio overhead |
| Worker allocation | 2 vCPUs, 2 GiB RAM |
| Effective input retention | 24 hours of billed storage |
| Output | One JSON download of 100 KiB; no annotated video |
| Processing speed | 5x input duration, plus 10 seconds overhead |
| Attempts | One successful attempt per analysis |
| Geography | Worker and regional bucket both in `us-central1`; ordinary US result download |
| Pricing | On-demand list prices before free tier and tax |

Compute uses the Cloud Run **Jobs** rates of $0.000018/vCPU-second and $0.000002/GiB-second, with a **60-second minimum per started worker**. A 2-vCPU/2-GiB worker therefore costs $0.000040 per billed second. The short API service uses a different, request-based rate. [Cloud Run pricing](https://cloud.google.com/run/pricing).

Cloud Storage Standard is $0.000027397/GiB-hour here (approximately $0.02/GiB-month). Input transfer and same-location bucket-to-worker transfer are free; storage operations still apply. Use $0.12/GiB for the modeled result download. Regional Standard operations are $0.005 per 1,000 Class A and $0.0004 per 1,000 Class B operations. [Cloud Storage pricing](https://cloud.google.com/storage/pricing).

Allow **$0.0001 per analysis** for small API/dispatcher requests, queue delivery, database operations, and storage operations. This is a workload assumption, not a flat provider fee. It is suitable only for modest status traffic and compact metadata. For context, Tasks costs $0.40 per million billable operations after its free tier; a regional Firestore read costs $0.03 per 100,000 documents and a write $0.09 per 100,000. Approximately three aggregate API container-seconds, twenty document reads, five writes, two queue operations, and a few object operations fit roughly this allowance. [Cloud Tasks pricing](https://cloud.google.com/tasks/pricing), [Firestore pricing](https://cloud.google.com/firestore/pricing).

The arithmetic, with duration `D` in seconds:

```text
processing_seconds = 5 * D
billed_seconds = max(60, processing_seconds + 10)
worker_cost = billed_seconds * (2 * 0.000018 + 2 * 0.000002)

input_bytes = D * 12,000,000 / 8
input_GiB = input_bytes / 1,073,741,824
input_storage_cost = input_GiB * 0.000027397 * 24

result_download_cost = (100 * 1024 / 1,073,741,824) * 0.12
other_variable_allowance = 0.0001

variable_cost = worker_cost + input_storage_cost
              + result_download_cost + other_variable_allowance
```

Billing is based on allocated CPU and memory multiplied by billed lifetime, not the CPU-seconds observed by a profiler. Container startup/download/write overhead counts; a user's pre-job upload wait does not occupy the analysis worker. Queue wait adds latency, even when it does not consume analysis-worker compute.

| Per-video item | 10 seconds | 1 minute | 5 minutes |
| --- | ---: | ---: | ---: |
| Frames at 30 FPS | 300 | 1,800 | 9,000 |
| Input size, decimal MB | 15 MB | 90 MB | 450 MB |
| Estimated analysis time | 50 seconds | 5 minutes | 25 minutes |
| Billed worker lifetime | 60 seconds | 310 seconds | 1,510 seconds |
| Worker CPU + RAM | $0.002400 | $0.012400 | $0.060400 |
| Input storage for 24 hours | $0.000009 | $0.000055 | $0.000276 |
| JSON download | $0.000011 | $0.000011 | $0.000011 |
| API/queue/database/operations allowance | $0.000100 | $0.000100 | $0.000100 |
| Estimated variable total | **$0.002521** | **$0.012567** | **$0.060787** |
| Total in US cents | **0.252 cents** | **1.257 cents** | **6.079 cents** |
| Total plus 30% operating contingency | **$0.00328** | **$0.01634** | **$0.07902** |

The contingency is a budget margin for ordinary overhead/retries. It does not cover a worker that turns out to be several times slower. Free-tier usage may lower an actual small deployment's bill, but unit economics should not depend on it. The previous conversation's approximately $0.00176/10-second compute estimate omitted the job billing minimum and explicit startup overhead; the table above supersedes it for this deployment.

Cloud throughput is the largest unmeasured assumption. Holding the worker allocation and ten-second overhead constant gives this **compute-only sensitivity table**:

| Processing seconds per video second | 10-second input | 1-minute input | 5-minute input |
| --- | ---: | ---: | ---: |
| 2x, faster scenario | $0.0024 | $0.0052 | $0.0244 |
| 5x, baseline assumption | $0.0024 | $0.0124 | $0.0604 |
| 10x, slower scenario | $0.0044 | $0.0244 | $0.1204 |

If a full processed video is returned at the same assumed bitrate, one download adds approximately **$0.00168, $0.01006, or $0.05029**, respectively, in transfer charges alone. Video rendering/encoding and additional output storage are extra. Each repeated download incurs another transfer. The current `--output` uses `mp4v` without the 12-Mbps cap assumed here, so its actual file size must be measured; this is not a quote for that encoder's output.

The 24-hour storage estimate assumes a dedicated temporary bucket without object versioning or soft-delete retention. Default Cloud Storage soft delete retains deleted objects for another seven days, and those bytes remain billable. Leaving that default in place after a one-day input lifetime makes storage approximately eight times the modeled input-storage row. The user's original remains on the phone in the proposed workflow. [Soft delete behavior and temporary-object guidance](https://docs.cloud.google.com/storage/docs/soft-delete).

Illustrative monthly variable costs, assuming all videos in a column have that duration:

| Completed analyses per month | All 10-second videos | All 1-minute videos | All 5-minute videos |
| --- | ---: | ---: | ---: |
| 1,000 | $2.52 | $12.57 | $60.79 |
| 10,000 | $25.21 | $125.67 | $607.87 |
| 100,000 | $252.06 | $1,256.66 | $6,078.70 |

For a mixture of lengths, multiply each category's count by its unrounded unit estimate, add the categories, and then add actual shared platform overhead and any retries. For example, 10,000 analyses consisting of 70% ten-second, 20% one-minute, and 10% five-minute videos produce about $103.56 in modeled variable costs, or $134.63 with the 30% margin.

The tables are not a complete business budget. They exclude engineering, App Store membership/commissions, subscriptions/payment fees, domains, optional paid monitoring, authentication charges where applicable, CI/builds, image registry storage, long-term result history, and any deliberately always-on resources. Keep those as separate monthly entries instead of claiming they have a universal cost per video. Verbose per-frame logging and frequent status polling can also exceed the small per-analysis allowance.

Runtime and accuracy considerations affect the spending plan:

- 60 FPS doubles frame count relative to 30 FPS. 4K has four times as many pixels as 1080p. These are workload multipliers, not guaranteed runtime multipliers; do not discard frames or aggressively compress a tiny arrow just to meet the budget.
- A five-minute upload still requires scanning all frames, including periods when no arrow is visible. Trimming with sufficient lead-in and post-impact footage reduces work. Skipping idle segments needs a validated detector; it is not already part of this cost model.
- The script's `--roi` limits candidate searches, but stabilization and several image operations still process the full frame. It does not currently promise savings proportional to cropped area.
- Increasing CPU allocation does not guarantee proportional speedup. Benchmark cost per successful analysis as well as latency. With unchanged runtime, raising memory from 2 to 4 GiB increases the modeled worker rate by 10%.
- The default Cloud Run writable filesystem uses instance memory. Account for the input file and decoder/image buffers when validating 2 GiB. Large/high-bitrate files may need a larger worker, another temporary-storage strategy, or lower upload limits. [Cloud Run container filesystem](https://docs.cloud.google.com/run/docs/container-contract#file_system).
- A result marked `estimated` is not a visually confirmed landing. Charge and product design should account for videos that finish processing but produce no usable result.

Before committing to customer pricing, run representative 10-second, one-minute, and five-minute clips on the proposed cloud image. Include bright/dim footage, camera shake, no-shot sections, different phones/codecs, and 30/60 FPS. Measure median and slow-tail wall time, billed lifetime, peak memory, actual input/output sizes, retries, and detection success. Use these measured values to replace the five-times-duration and ten-second-overhead assumptions. No cloud services have been created and no paid benchmark was run for this document.
