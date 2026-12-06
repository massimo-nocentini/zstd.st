Extension { #name : 'ByteArray' }

{ #category : '*Zstd' }
ByteArray >> zstdCompressed [
	"One zstd frame of me, at the default level (3)"

	^ Zstd compress: self
]

{ #category : '*Zstd' }
ByteArray >> zstdCompressedLevel: anInteger [
	"One zstd frame of me, at level anInteger"

	^ Zstd compress: self level: anInteger
]

{ #category : '*Zstd' }
ByteArray >> zstdDecompressedMaxSize: anInteger [
	"The bytes of my zstd frames, at most anInteger of them (ZstdLimitExceeded beyond)"

	^ Zstd decompress: self maxSize: anInteger
]
