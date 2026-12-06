"
I free the C side of a `ZstdJobStream` when the image collects it before it was freed (`FinalizationRegistry default` sends me `finalize`): the backstop of `Zstd compressAsync:level:` and `decompressAsync:maxSize:` whose `AsyncJob` was dropped without its result, and of a `ZstdWriteStream` or `ZstdReadStream` dropped without `close`. I hold the stream's handle and the token of its session, never the stream; the stream sends me `forget` when it frees itself. I free nothing after an image restart, nor without the plugin, and at most once.
"
Class {
	#name : 'ZstdStreamFinalizer',
	#superclass : 'Object',
	#instVars : [
		'handle',
		'session'
	],
	#category : 'Zstd-Streams',
	#package : 'Zstd',
	#tag : 'Streams'
}

{ #category : 'instance creation' }
ZstdStreamFinalizer class >> handle: anInteger session: aSession [

	^ self new setHandle: anInteger session: aSession
]

{ #category : 'finalization' }
ZstdStreamFinalizer >> finalize [
	"Free the stream, once, when it belongs to this session and the plugin is there"

	| freeing |
	freeing := handle.
	handle := nil.
	freeing ifNil: [ ^ self ].
	(session == Smalltalk session and: [ ZstdPrimitives isAvailable ]) ifFalse: [ ^ self ].
	[ ZstdPrimitives primStreamFree: freeing ]
		on: ZstdError
		do: [ :error | error return: nil ]
]

{ #category : 'finalization' }
ZstdStreamFinalizer >> forget [
	"The stream freed itself"

	handle := nil
]

{ #category : 'accessing' }
ZstdStreamFinalizer >> handle [

	^ handle
]

{ #category : 'initialization' }
ZstdStreamFinalizer >> setHandle: anInteger session: aSession [

	handle := anInteger.
	session := aSession
]
