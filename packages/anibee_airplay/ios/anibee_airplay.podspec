Pod::Spec.new do |s|
  s.name             = 'anibee_airplay'
  s.version          = '0.1.0'
  s.summary          = 'AniBee AirPlay bridge'
  s.description      = 'System AirPlay route picker and AVPlayer hand-off for AniBee.'
  s.homepage         = 'https://github.com/blongo123/anibee'
  s.license          = { :type => 'MIT' }
  s.author           = { 'AniBee' => 'anibee@localhost' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
