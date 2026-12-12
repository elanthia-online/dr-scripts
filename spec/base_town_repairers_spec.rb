# frozen_string_literal: true

require 'yaml'
require_relative 'spec_helper'

# data/base-town.yaml repairers: every town with a repairer lists them as one
# `repairers:` list of {id, name}, the town's default first. repair.lic,
# mining-buddy, forestry-buddy and taskmaster read the list (and fall back to
# the older metal_repair / leather_repair keys for a data/custom copy).
RSpec.describe 'base-town.yaml repairers' do
  let(:towns) { YAML.load_file(File.expand_path('../data/base-town.yaml', __dir__), aliases: true) }

  def names(town)
    towns[town]['repairers'].map { |entry| entry['name'] }
  end

  it 'has no town left on the older metal_repair / leather_repair keys' do
    expect(towns.select { |_town, data| data.key?('metal_repair') || data.key?('leather_repair') }.keys).to be_empty
  end

  it 'lists every repairer as an id and a name' do
    entries = towns.values.flat_map { |data| data['repairers'] || [] }
    expect(entries).not_to be_empty
    expect(entries).to all(match('id' => be_a(Integer), 'name' => be_a(String)))
  end

  it 'gives each town that had a repairer its list, with the one repairer it had' do
    {
      'Crossing' => %w[Catrox], 'Leth Deriel' => %w[Verrys], 'Shard' => %w[Ylono], 'Steelclaw Clan' => %w[Granzer],
      'Wolf Clan' => %w[Randal], 'Riverhaven' => %w[Unspiek], "Rossman's Landing" => %w[Unspiek], 'Ratha' => %w[Raven],
      "Mer'Kresh" => %w[Diwitt], 'Hibarnhvidar' => %w[Ladar], 'Boar Clan' => %w[Tuzra], "Muspar'i" => %w[Fekoeti],
      "Hara'jaal" => %w[Ushei]
    }.each do |town, expected|
      expect(names(town)).to eq(expected), town
    end
  end

  it "puts Dagul first in Therenborough, Kamze first in Langenfirth, Shh'yris in Aesry and Osmandikar in Fang Cove" do
    expect(names('Therenborough')).to eq(%w[Dagul Kamze])
    expect(names('Langenfirth')).to eq(%w[Kamze Dagul])
    expect(names('Aesry')).to eq(%w[Shh'yris Sefu])
    expect(names('Fang Cove')).to eq(%w[Osmandikar Lakyan])
  end

  it 'keeps the room of each repairer the towns share' do
    expect(towns['Therenborough']['repairers'].to_h { |entry| [entry['name'], entry['id']] }).to eq('Dagul' => 12_218, 'Kamze' => 12_209)
    expect(towns['Langenfirth']['repairers']).to match_array(towns['Therenborough']['repairers'])
    expect(towns["Rossman's Landing"]['repairers']).to eq(towns['Riverhaven']['repairers'])
    expect(towns['Riverhaven']['repairers']).to eq([{ 'id' => 8737, 'name' => 'Unspiek' }])
  end
end
