"
I am signalled by everything that needs zstd when the VM has not got the `ZstdPlugin` (protocol 1), or has not got the `AsyncJobsPlugin` whose jobs it runs on (`Zstd isAvailable` answers false). There is no zstd in Smalltalk.
"
Class {
	#name : 'ZstdUnavailable',
	#superclass : 'ZstdError',
	#category : 'Zstd-Errors',
	#package : 'Zstd',
	#tag : 'Errors'
}

{ #category : 'accessing' }
ZstdUnavailable >> messageText [

	^ messageText ifNil: [ 'the VM has no ZstdPlugin (or no AsyncJobsPlugin): zstd is not available' ]
]
