"
I am signalled when a stream (`ZstdWriteStream`, `ZstdReadStream`) was opened in an earlier session of the image, and by a synchronous `Zstd compress:...` or `decompress:maxSize:` that was waiting for its jobs when the image was saved and started again: the VM of this session has no trace of them. Open the stream again, or run the work again. The `AsyncJob` of `Zstd compressAsync:level:` and `decompressAsync:maxSize:` belongs to its caller and signals AsyncJobs' own `AsyncJobStale` there, as it signals `AsyncJobFailed` for its other failures.
"
Class {
	#name : 'ZstdStale',
	#superclass : 'ZstdError',
	#category : 'Zstd-Errors',
	#package : 'Zstd',
	#tag : 'Errors'
}

{ #category : 'testing' }
ZstdStale >> isFromEarlierSession [

	^ true
]

{ #category : 'accessing' }
ZstdStale >> messageText [

	^ messageText ifNil: [ 'the zstd stream was opened in an earlier session of the image' ]
]
