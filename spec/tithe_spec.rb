# frozen_string_literal: true

require_relative 'spec_helper'

load_lic_class('tithe.lic', 'TitheActions')

# Every game line below is verbatim from a real game log:
#   You drop 5 silver dokoras into the almsbox and say a soft prayer as the coins clink in.
#     player log, 2022-01-04
#   You'll need to hold it first.
#     player log, 2022-09-20, the reply to the PUT in room 9517
#   You kneel down upon the ground.
#   As you kneel down to pray, you feel your head is not cleared enough to pay proper respect to Chadatru.
#   After clearing your thoughts, you pray deeply toward Chadatru.  A warm, soothing sensation washes over your soul.
#     player log, 2022-07 (tithe's own kneel and PRAY CHADATRU at room 13430), and the blessing
#     29-31 s after the prayer in every prayer of a 2025-01 player log
#   You start to pay respect to Chadatru again when you decide it would be inappropriate so soon.  You decide to wait awhile longer.
#     player log, 2022-05-31
#   You hear a soft voice say, "Thou should first attend to thy own woes before seeking to help others."
#     crossing-training's tithe PUT, quoted in dr-scripts#1180
#   You owe 1 gold, 9 silver, 4 bronze, and 1 copper Kronars to the Principality of Zoluren. (1941 copper Kronars)
#     player log, 2026-09-06, WEALTH's Debt: section (DRCM.debt reads the copper figure)
RSpec.describe TitheActions do
  let(:tithe) { TitheActions.allocate }
  let(:now) { Time.at(1_800_000_000) }

  let(:dropped_line) { 'You drop 5 silver dokoras into the almsbox and say a soft prayer as the coins clink in.' }
  let(:no_almsbox_line) { "You'll need to hold it first." }
  let(:debt_refusal_line) { 'You hear a soft voice say, "Thou should first attend to thy own woes before seeking to help others."' }
  let(:kneel_line) { 'You kneel down upon the ground.' }
  let(:pray_line) { 'As you kneel down to pray, you feel your head is not cleared enough to pay proper respect to Chadatru.' }
  let(:blessing_line) { 'After clearing your thoughts, you pray deeply toward Chadatru.  A warm, soothing sensation washes over your soul.' }
  let(:too_soon_line) do
    'You start to pay respect to Chadatru again when you decide it would be inappropriate so soon.  You decide to wait awhile longer.'
  end

  # Another player's speech: the game quotes what they say, so a quote comes
  # before any phrase they repeat.
  def spoken(text)
    %(Osrel says, "#{text}")
  end

  # Lich's DRC.bput: Strings become case-insensitive regexes, and the first line
  # that matches any of them returns the matched text ('' when none does).
  def bput_reads(command, lines)
    allow(DRC).to receive(:bput).with(command, any_args) do |_command, *matches|
      regexes = matches.map { |m| m.is_a?(Regexp) ? m : /#{m}/i }
      lines.lazy.filter_map { |line| regexes.filter_map { |regex| line.match(regex)&.to_a&.first }.first }.first || ''
    end
  end

  # Lich's matchtimeout: the lines arrive in order, the first that matches the
  # joined case-insensitive regex is returned; false once they run out (the
  # timeout). Records the seconds asked for.
  def matchtimeout_reads(lines, seconds: [])
    queue = lines.dup
    allow(tithe).to receive(:matchtimeout) do |secs, *strings|
      seconds << secs
      regex = /#{strings.flatten.join('|')}/i
      line = queue.shift until queue.empty? || line&.match?(regex)
      line&.match?(regex) ? line : false
    end
    seconds
  end

  def messages
    displayed = []
    allow(DRC).to receive(:message) { |text, *_| displayed << text }
    displayed
  end

  before do
    allow(Time).to receive(:now).and_return(now)
    $test_data.town = {
      'Shard'     => { 'currency' => 'dokoras', 'almsbox' => { 'id' => 13_143 } },
      'Crossing'  => { 'currency' => 'kronars', 'almsbox' => { 'id' => 741 } },
      'Fang Cove' => { 'currency' => 'dokoras' }
    }
    $test_data.theurgy = {
      'Shard'     => { 'chadatru_altar' => { 'id' => 13_430 } },
      'Crossing'  => { 'chadatru_altar' => { 'id' => 5844 } },
      'Fang Cove' => {}
    }
    allow(DRC).to receive(:wait_for_script_to_complete)
    allow(DRC).to receive(:fix_standing).and_return(true)
    allow(DRCM).to receive(:withdraw_exact_amount?).and_return(true)
    allow(DRCT).to receive(:walk_to).and_return(true)
    allow(tithe).to receive(:waitfor)
    bput_reads('put 5 silver dokoras in almsbox', [dropped_line])
  end

  context 'with the start banner' do
    it 'names the script and its version' do
      $test_settings = OpenStruct.new(hometown: 'Shard')
      shown = messages

      tithe.send(:initialize)

      expect(shown.first).to eq('== Tithe v1.0.3 ==')
    end
  end

  describe 'the tithe cooldown (T-01)' do
    before do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
    end

    it 'starts when the almsbox takes the coins' do
      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
    end

    it 'does not start, and says why, when the walk to the almsbox fails' do
      allow(DRCT).to receive(:walk_to).with(13_143).and_return(false)
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
      expect(DRC).not_to have_received(:bput).with(/^put /, any_args)
      expect(shown).to include(a_string_matching(/could not reach the almsbox at room 13143/))
    end

    it "does not start, and says why, on \"You'll need to hold it first.\" (no almsbox in the room)" do
      bput_reads('put 5 silver dokoras in almsbox', [no_almsbox_line])
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
      expect(shown).to include(a_string_matching(/did not take the coins \(You'll need to hold it first\.\)/))
    end

    it 'does not start when the put gets no reply it knows (bput timeout)' do
      bput_reads('put 5 silver dokoras in almsbox', ['Osrel Meraud  (98%)'])
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
      expect(shown).to include(a_string_matching(/did not take the coins \(no reply\)/))
    end

    it "does not start on 'attend to thy own woes'" do
      bput_reads('put 5 silver dokoras in almsbox', ['You should attend to thy own woes first.'])

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
    end

    it 'does not start, and names the refusal, when the almsbox refuses for a debt (the quoted soft voice)' do
      bput_reads('put 5 silver dokoras in almsbox', [debt_refusal_line])
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
      expect(shown).to include(a_string_matching(/did not take the coins \(You hear a soft voice say, "Thou should first attend/))
    end

    it 'starts when another player repeats the soft voice before the almsbox takes the coins' do
      bput_reads('put 5 silver dokoras in almsbox', [spoken(debt_refusal_line), dropped_line])

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
    end

    it 'does not start, and says why, when the 5 silver cannot be withdrawn' do
      allow(DRCM).to receive(:withdraw_exact_amount?).and_return(false)
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to be_nil
      expect(DRCT).not_to have_received(:walk_to)
      expect(shown).to include(a_string_matching(/could not withdraw 5 silver in Shard/))
    end

    it 'keeps an earlier tithe time when this tithe fails' do
      UserVars.tithe_timer = now - 3600
      bput_reads('put 5 silver dokoras in almsbox', [no_almsbox_line])

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now - 3600)
    end

    it 'skips a Cleric who tithed 9 minutes ago, and tithes one who tithed 10 minutes ago' do
      UserVars.tithe_timer = now - 540
      tithe.send(:initialize)
      expect(DRCM).not_to have_received(:withdraw_exact_amount?)

      UserVars.tithe_timer = now - 600
      TitheActions.allocate.tap do |again|
        allow(again).to receive(:waitfor)
        again.send(:initialize)
      end
      expect(DRCM).to have_received(:withdraw_exact_amount?).once
    end

    it 'runs no pay-debt while the cooldown runs' do
      UserVars.tithe_timer = now - 60

      tithe.send(:initialize)

      expect(DRC).not_to have_received(:wait_for_script_to_complete).with('pay-debt', anything)
      expect(DRCM).not_to have_received(:withdraw_exact_amount?)
    end

    it "does not end a Cleric's cooldown with force" do
      $parsed_args.force = 'force'
      UserVars.tithe_timer = now - 60

      tithe.send(:initialize)

      expect(DRCM).not_to have_received(:withdraw_exact_amount?)
      expect(UserVars.tithe_timer).to eq(now - 60)
    end

    it 'still says no almsbox is known while the cooldown runs' do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Fang Cove', tithe: true)
      UserVars.tithe_timer = now - 60
      shown = messages

      tithe.send(:initialize)

      expect(shown).to include(a_string_matching(/no almsbox is known in Fang Cove/))
    end

    ['But you do not', 'You should attend to thy own woes first.'].each do |refusal|
      it "starts when another player says \"#{refusal}\" before the almsbox takes the coins" do
        bput_reads('put 5 silver dokoras in almsbox', [spoken(refusal), dropped_line])

        tithe.send(:initialize)

        expect(UserVars.tithe_timer).to eq(now)
      end
    end

    it 'tithes a Paladin who tithed exactly 4 hours ago' do
      DRStats.guild = 'Paladin'
      UserVars.tithe_timer = now - (4 * 3600)

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
    end

    it 'gives false from check_tithe when the almsbox does not take the coins' do
      bput_reads('put 5 silver dokoras in almsbox', [no_almsbox_line])
      tithe.instance_variable_set(:@settings, $test_settings)
      tithe.instance_variable_set(:@town, 'Shard')
      allow(DRC).to receive(:message)

      expect(tithe.check_tithe).to be(false)
    end

    it 'skips a Paladin who tithed 3 hours 59 minutes ago' do
      DRStats.guild = 'Paladin'
      UserVars.tithe_timer = now - ((4 * 3600) - 60)

      tithe.send(:initialize)

      expect(DRCM).not_to have_received(:withdraw_exact_amount?)
    end
  end

  describe 'paying debt (T-02)' do
    it 'runs pay-debt before withdrawing the 5 silver, so the debt cannot take the tithe' do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
      order = []
      allow(DRC).to receive(:wait_for_script_to_complete).with('pay-debt', anything) { order << :pay_debt }
      allow(DRCM).to receive(:withdraw_exact_amount?) { order << :withdraw }

      tithe.send(:initialize)

      expect(order).to eq(%i[pay_debt withdraw])
    end

    it "checks the tithing town's debt after pay-debt and before withdrawing" do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
      order = []
      allow(DRC).to receive(:wait_for_script_to_complete).with('pay-debt', anything) { order << :pay_debt }
      allow(DRCM).to receive(:debt) { order << :debt; 0 }
      allow(DRCM).to receive(:withdraw_exact_amount?) { order << :withdraw }

      tithe.send(:initialize)

      expect(order).to eq(%i[pay_debt debt withdraw])
      expect(DRCM).to have_received(:debt).with('Shard')
    end

    # dr-scripts#8666: pay-debt read the default profile's hometown, not the
    # one `;tithe hunting` tithes in. spec/pay_debt_spec.rb checks pay-debt's side.
    it 'passes the settings files it was started with on to pay-debt' do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
      $parse_args_model = true
      $script_vars = ArgParserModel.script_vars('force hunting')

      tithe.send(:initialize)

      expect($settings_called_with).to eq(['hunting'])
      expect(DRC).to have_received(:wait_for_script_to_complete).with('pay-debt', ['hunting'])
    end

    context 'with fang_cove_override_town and a debt owed only there' do
      before do
        DRStats.guild = 'Cleric'
        $test_settings = OpenStruct.new(hometown: 'Fang Cove', fang_cove_override_town: 'Crossing', tithe: true)
        allow(DRCM).to receive(:debt) { |town| town == 'Crossing' ? 1941 : 0 }
      end

      it 'withdraws nothing, starts no cooldown and says why' do
        shown = messages

        tithe.send(:initialize)

        expect(DRCM).not_to have_received(:withdraw_exact_amount?)
        expect(DRC).not_to have_received(:bput).with(/^put /, any_args)
        expect(UserVars.tithe_timer).to be_nil
        expect(shown).to include(a_string_matching(/you owe 1941 copper kronars in debt.*Not tithing\./))
      end

      it 'withdraws nothing on the next run either, while the debt stays' do
        tithe.send(:initialize)
        TitheActions.allocate.send(:initialize)

        expect(DRCM).not_to have_received(:withdraw_exact_amount?)
      end
    end

    it 'tithes in fang_cove_override_town when only the hometown owes a debt' do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Fang Cove', fang_cove_override_town: 'Crossing', tithe: true)
      allow(DRCM).to receive(:debt) { |town| town == 'Fang Cove' ? 4050 : 0 }
      bput_reads('put 5 silver kronars in almsbox', ['You drop 5 silver kronars into the almsbox and say a soft prayer as the coins clink in.'])

      tithe.send(:initialize)

      expect(DRCM).to have_received(:withdraw_exact_amount?).with('5 silver', $test_settings, 'Crossing')
      expect(UserVars.tithe_timer).to eq(now)
    end
  end

  describe 'the town and the almsbox (T-04)' do
    before { DRStats.guild = 'Cleric' }

    it "tithes in fang_cove_override_town: that town's almsbox, bank and coins" do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Crossing', tithe: true)
      bput_reads('put 5 silver kronars in almsbox', ['You drop 5 silver kronars into the almsbox and say a soft prayer as the coins clink in.'])

      tithe.send(:initialize)

      expect(DRCM).to have_received(:withdraw_exact_amount?).with('5 silver', $test_settings, 'Crossing')
      expect(DRCT).to have_received(:walk_to).with(741)
      expect(DRC).to have_received(:bput).with('put 5 silver kronars in almsbox', any_args)
      expect(UserVars.tithe_timer).to eq(now)
    end

    it 'says so, and withdraws nothing, when the town has no almsbox and tithe_almsbox is unset' do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Fang Cove', tithe: true)
      shown = messages

      tithe.send(:initialize)

      expect(DRCM).not_to have_received(:withdraw_exact_amount?)
      expect(shown).to include(a_string_matching(/no almsbox is known in Fang Cove.*tithe_almsbox/))
    end

    it 'uses tithe_almsbox in a town with no almsbox data' do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Fang Cove', tithe: true, tithe_almsbox: 13_143)

      tithe.send(:initialize)

      expect(DRCT).to have_received(:walk_to).with(13_143)
      expect(UserVars.tithe_timer).to eq(now)
    end

    it "names the box 'almsbox' when tithe_almsbox overrides the town's almsbox, not the town's noun" do
      $test_data.town['Shard']['almsbox']['noun'] = 'coffer'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true, tithe_almsbox: 2_222)

      tithe.send(:initialize)

      expect(DRCT).to have_received(:walk_to).with(2_222)
      expect(DRC).to have_received(:bput).with('put 5 silver dokoras in almsbox', any_args)
    end

    it "names the box by the town's noun when the room comes from the town data" do
      $test_data.town['Shard']['almsbox']['noun'] = 'coffer'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
      bput_reads('put 5 silver dokoras in coffer', ['You drop 5 silver dokoras into the coffer and say a soft prayer as the coins clink in.'])

      tithe.send(:initialize)

      expect(DRC).to have_received(:bput).with('put 5 silver dokoras in coffer', any_args)
      expect(UserVars.tithe_timer).to eq(now)
    end
  end

  describe 'guilds other than Cleric and Paladin (T-06)' do
    before do
      DRStats.guild = 'Empath'
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: true)
    end

    it 'skips the tithe with a message that names ;tithe force' do
      shown = messages

      tithe.send(:initialize)

      expect(DRCM).not_to have_received(:withdraw_exact_amount?)
      expect(shown).to include(a_string_matching(/;tithe force/))
    end

    it 'names ;tithe force, not the missing almsbox, in a town with no almsbox' do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Fang Cove', tithe: true)
      shown = messages

      tithe.send(:initialize)

      expect(shown).to include(a_string_matching(/;tithe force/))
      expect(shown).not_to include(a_string_matching(/no almsbox/))
    end

    it 'tithes with force, without the message' do
      $parsed_args.force = 'force'
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
      expect(shown).not_to include(a_string_matching(/;tithe force/))
    end

    it "reads ';tithe force' as the force argument, not as a settings profile" do
      $parse_args_model = true
      $script_vars = ArgParserModel.script_vars('force')

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
      expect(Array($settings_called_with)).not_to include('force')
    end

    it 'tithes a Paladin without force, and without the message' do
      DRStats.guild = 'Paladin'
      shown = messages

      tithe.send(:initialize)

      expect(UserVars.tithe_timer).to eq(now)
      expect(shown).not_to include(a_string_matching(/;tithe force/))
    end

    it "reads any other argument as the settings profile (';tithe hunting')" do
      DRStats.guild = 'Cleric'
      $parse_args_model = true
      $script_vars = ArgParserModel.script_vars('hunting')

      tithe.send(:initialize)

      expect(Array($settings_called_with)).to eq(['hunting'])
    end

    it 'says nothing when tithe is off' do
      $test_settings = OpenStruct.new(hometown: 'Shard', tithe: false)
      shown = messages

      tithe.send(:initialize)

      expect(shown).not_to include(a_string_matching(/;tithe force/))
    end
  end

  describe 'the Chadatru prayer (T-03)' do
    before do
      DRStats.guild = 'Paladin'
      $test_settings = OpenStruct.new(hometown: 'Shard', pray_to_chadatru: true)
      UserVars.chadatru_prayer_last = now - 7200
      bput_reads('kneel', [kneel_line])
      bput_reads('pray chadatru', [pray_line])
    end

    it 'waits at most 60 seconds for the blessing, then stands and starts the prayer cooldown' do
      seconds = matchtimeout_reads(['Osrel Meraud  (98%)', blessing_line])

      tithe.send(:initialize)

      expect(seconds).to eq([60])
      expect(tithe).not_to have_received(:waitfor)
      expect(DRC).to have_received(:fix_standing)
      expect(UserVars.chadatru_prayer_last).to eq(now)
    end

    it "does not take a pilgrim badge's bare blessing line for Chadatru's" do
      matchtimeout_reads(['A warm, soothing sensation washes over your soul.'])

      tithe.send(:initialize)

      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
    end

    it 'gives up after the wait, stands, says so, and leaves the cooldown as it was' do
      matchtimeout_reads(['Osrel Meraud  (98%)'])
      shown = messages

      tithe.send(:initialize)

      expect(DRC).to have_received(:fix_standing)
      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
      expect(shown).to include(a_string_matching(/no blessing from Chadatru within 60 seconds/))
    end

    it 'stands and starts the cooldown when the game says it is too soon to pray again' do
      bput_reads('pray chadatru', [too_soon_line])
      matchtimeout_reads([])

      tithe.send(:initialize)

      expect(DRC).to have_received(:fix_standing)
      expect(UserVars.chadatru_prayer_last).to eq(now)
    end

    it 'does not kneel, says so, and leaves the cooldown as it was when the walk to the altar fails' do
      allow(DRCT).to receive(:walk_to).with(13_430).and_return(false)
      shown = messages

      tithe.send(:initialize)

      expect(DRC).not_to have_received(:bput).with('kneel', any_args)
      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
      expect(shown).to include(a_string_matching(/could not reach Chadatru's altar at room 13430/))
    end

    it 'says so through DRC.message, not an uppercase echo, when the town has no altar' do
      $test_settings = OpenStruct.new(hometown: 'Shard', fang_cove_override_town: 'Fang Cove', pray_to_chadatru: true)
      shown = messages

      tithe.send(:initialize)

      expect(DRCT).not_to have_received(:walk_to)
      expect(shown).to include(a_string_matching(/no Chadatru altar is known in Fang Cove/))
      expect(displayed_messages).not_to include(a_string_matching(/CHADATRU PRAYER SUPPORT/))
    end

    it 'kneels before it prays' do
      matchtimeout_reads([blessing_line])

      tithe.send(:initialize)

      expect(DRC).to have_received(:bput).with('kneel', any_args).ordered
      expect(DRC).to have_received(:bput).with('pray chadatru', any_args).ordered
    end

    it 'stands, says so, and leaves the cooldown as it was when PRAY CHADATRU gets no reply' do
      bput_reads('pray chadatru', ['Osrel Meraud  (98%)'])
      shown = messages

      tithe.send(:initialize)

      expect(DRC).to have_received(:fix_standing)
      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
      expect(shown).to include('Tithe: no reply to PRAY CHADATRU. The prayer cooldown is not started.')
    end

    it 'does not take another player saying "decide it would be inappropriate" for the game' do
      bput_reads('pray chadatru', [spoken('I decide it would be inappropriate so soon.')])

      tithe.send(:initialize)

      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
    end

    it 'does not wait for a blessing when another player says "As you kneel"' do
      bput_reads('pray chadatru', [spoken('As you kneel, think of Chadatru.')])
      seconds = matchtimeout_reads([blessing_line])

      tithe.send(:initialize)

      expect(seconds).to be_empty
      expect(UserVars.chadatru_prayer_last).to eq(now - 7200)
    end

    it 'prays on the first run, when no prayer time is stored' do
      UserVars.chadatru_prayer_last = nil
      matchtimeout_reads([blessing_line])

      tithe.send(:initialize)

      expect(DRCT).to have_received(:walk_to).with(13_430)
      expect(UserVars.chadatru_prayer_last).to eq(now)
    end

    it 'does not pray for a Cleric with pray_to_chadatru on' do
      DRStats.guild = 'Cleric'
      $test_settings = OpenStruct.new(hometown: 'Shard', pray_to_chadatru: true, tithe: false)

      tithe.send(:initialize)

      expect(DRCT).not_to have_received(:walk_to)
      expect(DRC).not_to have_received(:bput).with('pray chadatru', any_args)
    end

    it 'does not pray within the hour' do
      UserVars.chadatru_prayer_last = now - 3599

      tithe.send(:initialize)

      expect(DRCT).not_to have_received(:walk_to)
    end
  end
end
