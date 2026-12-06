"restart.st -- the save and the restart of an image while Zstd works (packages Zstd of zstd.st and
AsyncJobs of vm-plugins-primitives.st; the ZstdPlugin and the AsyncJobsPlugin of the VM).  Run it
twice on a COPY of an image that has Zstd, with the same VM:

	pharo --headless copy.image st restart.st     # 1: saves the image and quits
	pharo --headless copy.image st restart.st     # 2: checks the restart, prints the verdict, quits

Run 1 starts, and saves while they run: a forked synchronous `Zstd compress:level:` (level 19, 8 MiB:
seconds of jobs) and a forked `Zstd decompress:maxSize:` (16 MiB), both waiting for their jobs; a
ZstdWriteStream with 3 MiB submitted at level 3; a ZstdReadStream with 5 bytes read; the AsyncJob
of `Zstd compressAsync:level:` (level 19, the same 8 MiB).  The 8 MiB are text that does not repeat
(words picked by a generator, as ZstdTest>>#text: makes them): level 19 takes seconds on them
everywhere, while a text that repeats every 1.3 MB, as `big` does, compressed to 54,711 bytes in
about the 200 ms run 1 waits on WebAssembly, and its end could fall between run 1's look and the
snapshot.  Run 2, in the new session: the forked compression signalled
ZstdStale (a ZstdError, caught by `on: ZstdError`); the decompression signalled ZstdStale too, or
answered its size: its jobs may end before the save, or between the moment run 1 reads its state
and the snapshot, after which nothing of it touches the plugin (its last job's output is in the
image); the write stream's close and the read stream's upToEnd signal ZstdStale; the AsyncJob signals AsyncJobStale (it belongs to its caller,
as AsyncJobFailed does); none of them submitted a job in the new session (the VM's count of submits
is 0 until the new round trip: a decompression that answered its size there did it without the
plugin, and none ran again); a new compression and decompression work; the plugin has no stream open
and the pool no job once they are done.  The write stream is at level 3, not 19: three level-19
contexts (some 90 MB each) and the 16 MiB decompression do not fit the plugin's budget of held C
memory on WebAssembly (256 MiB), where a submit then failed with a ZstdError before the save.  Prints 'Zstd restart ok' and exits 0, or 'Zstd restart
FAILED ...' and exits 1.  No exclamation mark in this file: the chunk reader of st would split there."

| out phase failures check |
out := Stdio stdout.
failures := OrderedCollection new.
check := [ :ok :label | ok ifFalse: [ failures add: label ] ].
phase := Smalltalk globals at: #ZstdRestartPhase ifAbsent: [ 0 ].
Zstd isAvailable ifFalse: [
	out nextPutAll: 'Zstd restart FAILED: no ZstdPlugin (or no AsyncJobsPlugin)'; lf; flush.
	Smalltalk exit: 1 ].
phase = 0
	ifTrue: [
		| text big words noise state compressed writer reader async |
		text := ((1 to: 200000) inject: (WriteStream on: String new) into: [ :stream :i |
			         stream nextPutAll: i printString; space; yourself ]) contents asByteArray.
		big := ByteArray new: 16 * 1048576 streamContents: [ :stream |
			       [ stream position < (16 * 1048576 - text size) ] whileTrue: [ stream nextPutAll: text ] ].
		words := #( 'the ' 'zstd ' 'frame ' 'of ' 'a ' 'stream ' 'job ' 'pool ' 'image ' 'window ' 'level ' 'thread ' 'slice ' 'chunk ' 'and ' 'in ' ) collect: [ :each | each asByteArray ].
		state := 12345.
		noise := (ByteArray new: 8 * 1048576 + 16 streamContents: [ :stream |
			         [ stream position < (8 * 1048576) ] whileTrue: [
				         state := state * 1103515245 + 12345 bitAnd: 16r7FFFFFFF.
				         stream nextPutAll: (words at: (state bitShift: -16) \\ words size + 1) ] ]) first: 8 * 1048576.
		compressed := Zstd compress: big level: 1.
		writer := ZstdWriteStream on: (WriteStream on: ByteArray new).
		writer level: 3.
		writer nextPutAll: (big first: 3 * 1048576).
		reader := ZstdReadStream on: (ReadStream on: compressed) maxSize: big size.
		check value: (reader next: 5) = (big first: 5) value: 'the read stream''s first bytes'.
		async := Zstd compressAsync: noise level: 19.
		#( #ZstdRestartCompress #ZstdRestartDecompress ) do: [ :name | Smalltalk globals at: name put: #running ].
		[ Smalltalk globals at: #ZstdRestartCompress put: ([ (Zstd compress: noise level: 19) size ]
			  on: ZstdError
			  do: [ :error | error class name ]) ] forkAt: Processor userBackgroundPriority.
		[ Smalltalk globals at: #ZstdRestartDecompress put: ([ (Zstd decompress: compressed maxSize: big size) size ]
			  on: ZstdError
			  do: [ :error | error class name ]) ] forkAt: Processor userBackgroundPriority.
		(Delay forMilliseconds: 200) wait.
		check value: (AsyncJobs info at: #running) > 0 value: 'no job runs at the save'.
		check value: (Smalltalk globals at: #ZstdRestartCompress) == #running value: 'the compression ended before the save'.
		check value: async isDone not value: 'the AsyncJob ended before the save'.
		Smalltalk globals
			at: #ZstdRestartWriter put: writer;
			at: #ZstdRestartReader put: reader;
			at: #ZstdRestartAsync put: async;
			at: #ZstdRestartBigSize put: big size;
			at: #ZstdRestartDecompressAtSave put: (Smalltalk globals at: #ZstdRestartDecompress);
			at: #ZstdRestartFailures put: failures asArray;
			at: #ZstdRestartPhase put: 1.
		out nextPutAll: 'Zstd restart: saved while jobs run (run me again)'; lf; flush.
		Smalltalk snapshot: true andQuit: true ]
	ifFalse: [
		| deadline stale data back info |
		failures addAll: (Smalltalk globals at: #ZstdRestartFailures).
		deadline := Time millisecondClockValue + 5000.
		[ ((Smalltalk globals at: #ZstdRestartCompress) ~~ #running and: [ (Smalltalk globals at: #ZstdRestartDecompress) ~~ #running ])
			or: [ Time millisecondClockValue > deadline ] ] whileFalse: [ (Delay forMilliseconds: 10) wait ].
		check value: (Smalltalk globals at: #ZstdRestartCompress) == #ZstdStale value: 'the compression got ' , (Smalltalk globals at: #ZstdRestartCompress) printString.
		"the decompression may have ended before the save: then it answered its size; running when run 1 read it, it may still end before the snapshot (WebAssembly: its jobs take about the 200 ms run 1 waits)"
		check
			value: ((Smalltalk globals at: #ZstdRestartDecompress) = (Smalltalk globals at: #ZstdRestartBigSize)
				 or: [ (Smalltalk globals at: #ZstdRestartDecompressAtSave) == #running
						 and: [ (Smalltalk globals at: #ZstdRestartDecompress) == #ZstdStale ] ])
			value: 'the decompression got ' , (Smalltalk globals at: #ZstdRestartDecompress) printString , ' (at the save: '
				, (Smalltalk globals at: #ZstdRestartDecompressAtSave) printString , ')'.
		stale := [ :label :block |
		         check
			         value: ([ block value. false ]
					          on: ZstdStale
					          do: [ :error | error return: ((error isKindOf: ZstdError) and: [ error isFromEarlierSession ]) ])
			         value: label , ' does not signal ZstdStale' ].
		stale value: 'the write stream''s close' value: [ (Smalltalk globals at: #ZstdRestartWriter) close ].
		stale value: 'the read stream''s upToEnd' value: [ (Smalltalk globals at: #ZstdRestartReader) upToEnd ].
		check
			value: ([ (Smalltalk globals at: #ZstdRestartAsync) wait. false ]
					 on: AsyncJobStale
					 do: [ :error | error return: true ])
			value: 'the AsyncJob does not signal AsyncJobStale'.
		check
			value: (AsyncJobs info at: #submitted) = 0
			value: 'jobs submitted in the new session before its round trip: ' , (AsyncJobs info at: #submitted) printString.
		data := (ByteArray new: 3 * 1048576 + 7) collectWithIndex: [ :each :i | (i * i \\ 7919) \\ 16 + 97 ].
		back := Zstd decompress: (Zstd compress: data level: 3) maxSize: data size.
		check value: back = data value: 'a new round trip'.
		deadline := Time millisecondClockValue + 5000.
		[ info := AsyncJobs info.
		  ((info at: #queued) + (info at: #running) = 0 and: [ (Zstd info at: #openStreams) = 0 ])
			  or: [ Time millisecondClockValue > deadline ] ] whileFalse: [ (Delay forMilliseconds: 10) wait ].
		check value: (info at: #queued) + (info at: #running) = 0 value: 'jobs left ' , info printString.
		check value: (Zstd info at: #openStreams) = 0 value: 'streams left ' , Zstd info printString.
		out
			nextPutAll: (failures isEmpty
					 ifTrue: [ 'Zstd restart ok' ]
					 ifFalse: [ 'Zstd restart FAILED: ' , (failures joinUsing: '; ') ]);
			lf;
			flush.
		Smalltalk exit: (failures isEmpty ifTrue: [ 0 ] ifFalse: [ 1 ]) ]
