# frozen_string_literal: true

require 'yaml'
require_relative 'spec_helper'

# profiles/base.yaml theurgy_whitelist against theurgy.lic's TheurgyActions#all_rituals.
#
# get_rituals keeps only the rituals whose method name is in theurgy_whitelist,
# so a ritual all_rituals can return but the default whitelist lacks never runs
# on default settings. kiss_altar was missing from 2017 (0d4e51b8) until R-17.
#
# The ritual names are read from the theurgy.lic source rather than by calling
# all_rituals, because each entry sits behind a circle, skill, town or data gate
# and a single call only ever returns the entries whose gates are open.
RSpec.describe 'profiles/base.yaml theurgy_whitelist' do
  # Rituals all_rituals can return that are left out of the default whitelist on
  # purpose, as method name => reason. Empty: every ritual is on by default
  # (embarass_myself is listed there and switched off by theurgy_blacklist).
  def self.deliberately_not_whitelisted
    {}
  end

  # Profiles carry !ruby/regexp tags, so they load the way Lich loads them.
  def self.base_profile
    YAML.unsafe_load_file(File.expand_path('../profiles/base.yaml', __dir__))
  end

  # Method names in the `method: :name` entries between `def all_rituals` and
  # the next method definition in theurgy.lic.
  def self.ritual_methods
    source = File.read(File.expand_path('../theurgy.lic', __dir__))
    body = source[/^  def all_rituals\n(.*?)^  def /m, 1]
    raise 'def all_rituals not found in theurgy.lic' unless body

    body.scan(/method: :(\w+)/).flatten.uniq
  end

  let(:whitelist) { self.class.base_profile['theurgy_whitelist'] }

  it 'reads the rituals from the all_rituals source, kiss_altar and embarass_myself among them' do
    expect(self.class.ritual_methods).to include('tithe', 'kiss_altar', 'clean_anloral', 'embarass_myself')
    expect(self.class.ritual_methods).not_to include('commune_eluned')
  end

  it 'is a list of method names, not blank (a blank whitelist is nil, and nil crashes get_rituals at startup)' do
    expect(whitelist).to be_an(Array)
    expect(whitelist).to all(be_a(String))
  end

  ritual_methods.each do |name|
    next if deliberately_not_whitelisted.key?(name)

    it "whitelists #{name} by default" do
      expect(whitelist).to include(name)
    end
  end

  it 'names only rituals all_rituals can return' do
    expect(whitelist - self.class.ritual_methods).to be_empty
  end

  it 'excludes on purpose only rituals all_rituals can still return' do
    expect(self.class.deliberately_not_whitelisted.keys - self.class.ritual_methods).to be_empty
  end

  # The sample setups copy the base.yaml list, switching rituals off by
  # commenting their entry out (`#- study_wall`). A ritual with neither a live
  # nor a commented-out entry is one the copy never offered (kiss_altar was
  # missing from both Cleric samples until R-17).
  describe 'sample setups' do
    sample_paths = Dir[File.expand_path('../profiles/Samples/**/*-setup.yaml', __dir__)].select do |path|
      File.read(path).match?(/^theurgy_whitelist:/)
    end

    it 'finds the two Cleric samples that carry a theurgy_whitelist' do
      expect(sample_paths.map { |path| File.basename(path) }).to include('Tayken-setup.yaml', 'Kheslyn-setup.yaml')
    end

    sample_paths.each do |path|
      name = path.delete_prefix("#{File.expand_path('..', __dir__)}/")

      it "#{name} lists every ritual, or names it in a commented-out entry" do
        listed = YAML.unsafe_load_file(path)['theurgy_whitelist']
        commented = File.read(path).scan(/^\s*#\s*-\s*(\w+)\s*$/).flatten
        expect(self.class.ritual_methods - listed - commented).to be_empty
      end

      it "#{name} names only rituals all_rituals can return" do
        expect(YAML.unsafe_load_file(path)['theurgy_whitelist'] - self.class.ritual_methods).to be_empty
      end
    end
  end
end
