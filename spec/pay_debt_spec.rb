# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'
require 'yaml'
require_relative 'spec_helper'

load_lic_class('pay-debt.lic', 'PayDebt')

# pay-debt's arguments: `sack`, a province, and (dr-scripts#8666) settings
# files, as tithe passes on the ones it was started with.
#
# The debt is the copper figure of WEALTH's Debt: section, which DRCM.debt
# reads:
#   You owe 1 gold, 9 silver, 4 bronze, and 1 copper Kronars to the Principality of Zoluren. (1941 copper Kronars)
#     player log, 2026-09-06
RSpec.describe PayDebt do
  let(:script_dir) { Dir.mktmpdir('pay-debt-profiles') }
  let(:town_data) { YAML.unsafe_load_file(File.expand_path('../data/base-town.yaml', __dir__)) }

  # The issue's example: the default profile's hometown is Shard, the hunting
  # profile's is Crossing.
  let(:default_settings) { OpenStruct.new(hometown: 'Shard', sell_loot_money_on_hand: '3 silver') }
  let(:hunting_settings) { OpenStruct.new(hometown: 'Crossing', sell_loot_money_on_hand: '3 silver') }

  # Debt owed per town, as DRCM.debt reads it.
  let(:debts) { Hash.new(0) }

  before do
    $parse_args_model = true
    stub_const('SCRIPT_DIR', script_dir)
    FileUtils.mkdir_p(File.join(script_dir, 'profiles'))
    File.write(File.join(script_dir, 'profiles', 'Testchar-hunting.yaml'), "hometown: Crossing\n")
    $test_data.town = town_data
    $settings_called_with = :never
    # Lich's get_settings reads <Character>-setup.yaml, then each file named.
    allow_any_instance_of(PayDebt).to receive(:get_settings) do |_pay_debt, files = []|
      $settings_called_with = files
      files == ['hunting'] ? hunting_settings : default_settings
    end
    # The nearest debt office of a province is the first one listed.
    room = double('room')
    allow(room).to receive(:find_nearest) { |ids| ids.first }
    allow(Room).to receive(:current).and_return(room)
    allow(DRCM).to receive(:debt) { |town| debts[town] }
    allow(DRCM).to receive(:ensure_copper_on_hand).and_return(true)
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput).and_return('')
  end

  after { FileUtils.rm_rf(script_dir) }

  # The commands sent with fput (the harness queues them).
  def sent
    Array.new(sent_messages.size) { sent_messages.pop }
  end

  # Starts pay-debt as Lich does for `;pay-debt <line>`.
  def run_typed(line)
    $script_vars = ArgParserModel.script_vars(line)
    PayDebt.new
  end

  # Starts pay-debt as DRC.wait_for_script_to_complete('pay-debt', args) does.
  def run_from_caller(args)
    $script_vars = ArgParserModel.caller_vars(args)
    PayDebt.new
  end

  describe 'the profile (dr-scripts#8666)' do
    it "checks and pays the debt in the chosen profile's hometown, in its coins" do
      debts['Crossing'] = 1941

      run_typed('hunting')

      expect($settings_called_with).to eq(['hunting'])
      expect(DRCM).to have_received(:debt).with('Crossing')
      expect(DRCM).not_to have_received(:debt).with('Shard')
      expect(DRCM).to have_received(:ensure_copper_on_hand).with(1941, hunting_settings)
      expect(DRCT).to have_received(:walk_to).with(8282)
      expect(sent).to eq(['pay 1941'])
    end

    it "checks the default profile's hometown when no profile is named" do
      run_typed('')

      expect($settings_called_with).to eq([])
      expect(DRCM).to have_received(:debt).with('Shard')
    end

    it 'gets the profile tithe passes on, so both use the same hometown' do
      debts['Crossing'] = 1941

      run_from_caller(['hunting'])

      expect(DRCM).to have_received(:debt).with('Crossing')
    end
  end

  describe 'the province and sack arguments' do
    it 'pays in the province given, with the default profile' do
      run_typed('zoluren')

      expect($settings_called_with).to eq([])
      expect(DRCM).to have_received(:debt).with('Crossing')
    end

    it "collects the sack from the given province's guard house" do
      run_typed('sack ilithi')

      expect(DRCM).to have_received(:debt).with('Shard')
      expect(DRCT).to have_received(:walk_to).with(11_601)
      expect(DRC).to have_received(:bput).with('get Testchar sack', 'you reach for your sack')
      expect(sent).to be_empty
    end

    it "collects the sack in the chosen profile's hometown" do
      run_typed('sack hunting')

      expect($settings_called_with).to eq(['hunting'])
      expect(DRCM).to have_received(:debt).with('Crossing')
      expect(DRCT).to have_received(:walk_to).with(19_216)
    end
  end

  describe 'the callers' do
    it "runs crossing-training's call, with no arguments, on the default profile" do
      run_from_caller([])

      expect($settings_called_with).to eq([])
      expect(DRCM).to have_received(:debt).with('Shard')
    end

    it "runs jail-buddy's call, sack and the province, on the default profile" do
      run_from_caller(%w[sack therengia])

      expect($settings_called_with).to eq([])
      # Therenborough and Langenfirth share one debt office (room 3225), so
      # the province's town table keeps the later name for it.
      expect(DRCM).to have_received(:debt).with('Langenfirth')
      expect(DRCT).to have_received(:walk_to).with(7044)
      expect(DRC).to have_received(:bput).with('get Testchar sack', 'you reach for your sack')
    end
  end

  describe 'a word that is neither a province nor a settings file' do
    it 'stops, naming the word, before reading settings or checking the debt' do
      expect { run_typed('zolren') }.to raise_error(SystemExit)

      expect(DRC).to have_received(:message).with('pay-debt: not a province or a settings file: zolren')
      expect($settings_called_with).to eq(:never)
      expect(DRCM).not_to have_received(:debt)
    end

    it 'stops on a second province, which has no meaning, as it always did' do
      expect { run_typed('zoluren ilithi') }.to raise_error(SystemExit)

      expect($settings_called_with).to eq(:never)
      expect(DRCM).not_to have_received(:debt)
    end

    it 'finds the file in the game-instance profile directory Lich uses' do
      instance_dir = File.join(script_dir, 'data', 'DRX')
      FileUtils.mkdir_p(instance_dir)
      File.write(File.join(instance_dir, 'Testchar-task.yaml'), "hometown: Crossing\n")
      stub_const('DATA_DIR', File.join(script_dir, 'data'))
      XMLData.game = 'DRX'

      run_typed('task')

      expect($settings_called_with).to eq(['task'])
    end
  end
end
