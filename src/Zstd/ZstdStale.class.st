"
I am signalled when a stream (`ZstdWriteStream`, `ZstdReadStream`, or the work behind an `AsyncJob` of Zstd) was opened in an earlier session of the image: the VM of this session has no trace of it. Open it again.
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
