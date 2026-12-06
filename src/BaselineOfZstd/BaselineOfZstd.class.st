"
The baseline of Zstd (https://github.com/massimo-nocentini/zstd.st): zstd 1.6.0 (https://facebook.github.io/zstd) for Pharo 12 to 15, run in C by the `ZstdPlugin` of the VM (`plugins/ZstdPlugin` and `plugins/AsyncJobsPlugin` of https://github.com/massimo-nocentini/pharo-vm), on the asynchronous jobs of the VM core: a large input is compressed or decompressed by jobs on the VM's pool of threads while the image keeps running.

## Groups

- `Core` (the package `Zstd`: the facade `Zstd`, `ZstdWriteStream`, `ZstdReadStream`, the extensions of ByteArray, the primitives and the errors);
- `Tests` (`Zstd-Tests`);
- `Benchmarks` (`Zstd-Benchmarks`: the measurements of the gate G-A; not loaded by default);
- `default` loads `Core` and `Tests`.

## Dependencies

The group `Async` of vm-plugins-primitives.st (`BaselineOfVMPluginsPrimitives`: the packages `VM-Plugins-Services` and `AsyncJobs`, the image's half of the asynchronous jobs). A local load locks that baseline to a local clone first (the pharo-vm script `plugins/ZstdPlugin/tests/load-zstd.st` does so with the submodule `plugins/UtilsPlugin/vm-plugins-primitives.st`). Without the `ZstdPlugin` (or without the `AsyncJobsPlugin`) the packages load, and everything that needs zstd signals `ZstdUnavailable`.
"
Class {
	#name : 'BaselineOfZstd',
	#superclass : 'BaselineOf',
	#category : 'BaselineOfZstd',
	#package : 'BaselineOfZstd'
}

{ #category : 'baselines' }
BaselineOfZstd >> baseline: spec [

	<baseline>
	spec for: #common do: [
		spec baseline: 'VMPluginsPrimitives' with: [
			spec
				repository: 'github://massimo-nocentini/vm-plugins-primitives.st:master/src';
				loads: #( 'Async' ) ].
		spec
			package: 'Zstd' with: [ spec requires: #( 'VMPluginsPrimitives' ) ];
			package: 'Zstd-Tests' with: [ spec requires: #( 'Zstd' ) ];
			package: 'Zstd-Benchmarks' with: [ spec requires: #( 'Zstd' ) ].
		spec
			group: 'Core' with: #( 'Zstd' );
			group: 'Tests' with: #( 'Zstd-Tests' );
			group: 'Benchmarks' with: #( 'Zstd-Benchmarks' );
			group: 'default' with: #( 'Core' 'Tests' ) ]
]
