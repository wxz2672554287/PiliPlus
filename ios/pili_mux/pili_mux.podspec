Pod::Spec.new do |s|
  s.name         = 'pili_mux'
  s.version      = '1.0.0'
  s.summary      = 'Minimal LGPL FFmpeg stream-copy muxer (C ABI pili_mux) for PiliPlus'
  s.description  = 'Static C ABI wrapper around a minimal LGPL-only FFmpeg build, loaded from Dart FFI via DynamicLibrary.process().'
  s.homepage     = 'https://github.com/bggRGjQaUbCoE/PiliPlus'
  s.license      = { :type => 'LGPL-2.1-or-later' }
  s.author       = { 'PiliPlus' => 'example@example.com' }
  s.source       = { :path => '.' }
  s.ios.deployment_target = '14.0'
  s.static_framework = true
  s.vendored_libraries = 'libpili_mux.a'
  s.preserve_paths = 'libpili_mux.a', 'PiliMux.xcframework'

  # The archive is only referenced from Dart FFI (no Objective-C/Swift symbol
  # reference exists at link time), so force-load it into the Runner target
  # to keep pili_mux_* exported for DynamicLibrary.process() lookup.
  pili_mux_lib = File.expand_path('libpili_mux.a', __dir__)
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "' + pili_mux_lib + '"',
  }
end
