require_relative 'spec_helper'

# TendMe#initialize runs the full tend loop (pausing scripts, checking health,
# looping), so we extract the class with load_lic_class and exercise the guarded
# tend on a bare-allocated instance (TendMe.allocate). The game layer (DRC/DRCI/
# DRCH/get_settings/waitrt?) comes from the shared test harness; individual
# examples override return values with allow(...). Every example reads
# top-to-bottom (DAMP).
#
# The focus is tend_wound_safely: a guarded copy of DRCH.bind_wound that only
# disposes a dislodged item while it is in hand, so a maze eject (which clears
# your hands the instant a bolt drops) can never make dispose_trash's blind GET
# grab and trash the character's own like-named ammunition.
load_lic_class('tendme.lic', 'TendMe')

RSpec.describe TendMe do
  let(:tender) { TendMe.allocate }

  describe '#tend_wound_safely' do
    let(:removed_abdomen) do
      'You skillfully remove the crossbow bolt from your abdomen leaving the wound no worse than it was before.'
    end
    let(:tended) { 'That area is not bleeding.' }

    # -- Terminal (non-dislodge) results ------------------------------------
    it 'returns true on a successful tend' do
      allow(DRC).to receive(:bput).and_return('You work carefully at tending your wound.')
      expect(tender.tend_wound_safely('right arm')).to be true
    end

    it 'returns true when the area is already tended' do
      allow(DRC).to receive(:bput).and_return('That area has already been tended to.')
      expect(tender.tend_wound_safely('right arm')).to be true
    end

    it 'returns true when a parasite slips free' do
      allow(DRC).to receive(:bput).and_return('The blood mite slips free and quickly slithers away, vanishing from sight within moments.')
      expect(tender.tend_wound_safely('right arm')).to be true
    end

    it 'returns false when the tend fumbles' do
      allow(DRC).to receive(:bput).and_return('You fumble around with the bandages.')
      expect(tender.tend_wound_safely('right arm')).to be false
    end

    it 'returns false when too injured to tend' do
      allow(DRC).to receive(:bput).and_return('You are too injured for you to do that.')
      expect(tender.tend_wound_safely('right arm')).to be false
    end

    it 'returns false on a careless tend attempt' do
      allow(DRC).to receive(:bput).and_return('You carelessly attempt to remove the blood mite from your neck leaving the wound more severe than before.')
      expect(tender.tend_wound_safely('neck')).to be false
    end

    it 'returns false on a foolish tend attempt' do
      allow(DRC).to receive(:bput).and_return('You foolishly attempt to remove the blood mite from your right eye tearing the flesh and horribly aggravating the wound!')
      expect(tender.tend_wound_safely('right eye')).to be false
    end

    it 'passes the person argument through to the tend command' do
      expect(DRC).to receive(:bput).with('tend Muleoak right arm', any_args).and_return('You work carefully at tending')
      tender.tend_wound_safely('right arm', 'Muleoak')
    end

    # -- Dislodged lodged items --------------------------------------------
    it 'disposes a dislodged item that is in hand, then re-tends to a terminal' do
      allow(DRC).to receive(:bput).and_return(removed_abdomen, tended)
      allow(DRCI).to receive(:in_hands?).with('crossbow bolt').and_return(true)
      expect(DRCI).to receive(:dispose_trash).with('crossbow bolt', anything, anything)

      expect(tender.tend_wound_safely('abdomen')).to be true
    end

    # combat-trainer runs tendme as its child, so its ;kill can land after the
    # bolt is dislodged into the freed hand and before dispose_trash finishes.
    # before_dying must dispose of it first, or the LIFT of the lowered item has
    # no free hand.
    context 'when killed between the dislodge and the disposal' do
      def kill_while_disposing
        reached = Queue.new
        allow(DRC).to receive(:bput).and_return(removed_abdomen, tended)
        allow(DRCI).to receive(:dispose_trash) do
          reached << true
          sleep
        end
        worker = Thread.new { tender.tend_wound_safely('abdomen') }
        reached.pop
        worker.kill
        worker.join
        allow(DRCI).to receive(:dispose_trash) { |item, *| after_kill << [:dispose, item] }
      end

      # What the game was asked to do after the kill, in order.
      let(:after_kill) { [] }

      before do
        tender.instance_variable_set(:@lowered_item, 'target shield')
        allow(DRCI).to receive(:lift?) { |item| after_kill << [:lift, item] && true }
        allow(DRC).to receive(:message)
      end

      it 'disposes of the bolt still in hand, then lifts the lowered item, from before_dying' do
        allow(DRCI).to receive(:in_hands?).with('crossbow bolt').and_return(true)
        kill_while_disposing

        tender.put_back_after_kill

        expect(after_kill).to eq([[:dispose, 'crossbow bolt'], [:lift, 'target shield']])
      end

      it 'disposes of nothing from before_dying once the bolt has left the hand' do
        allow(DRCI).to receive(:in_hands?).with('crossbow bolt').and_return(true, false)
        kill_while_disposing

        tender.put_back_after_kill

        expect(after_kill).to eq([[:lift, 'target shield']])
      end

      it 'says so when the lowered item cannot be lifted' do
        allow(DRCI).to receive(:in_hands?).with('crossbow bolt').and_return(true)
        allow(DRCI).to receive(:lift?) { |item| after_kill << [:lift, item] && false }
        kill_while_disposing

        tender.put_back_after_kill

        expect(DRC).to have_received(:message).with(/tendme: could not pick up your target shield/)
      end
    end

    it 'does NOT dispose (never grabs a like-named item) when the dislodged item is gone from hand' do
      # The regression: the maze eject clears the hand before disposal runs.
      allow(DRC).to receive(:bput).and_return(removed_abdomen, tended)
      allow(DRCI).to receive(:in_hands?).with('crossbow bolt').and_return(false)
      expect(DRCI).not_to receive(:dispose_trash)

      tender.tend_wound_safely('abdomen')
    end

    it 'treats a nil in-hands result as not-in-hand and skips disposal' do
      allow(DRC).to receive(:bput).and_return(removed_abdomen, tended)
      allow(DRCI).to receive(:in_hands?).and_return(nil)
      expect(DRCI).not_to receive(:dispose_trash)

      tender.tend_wound_safely('abdomen')
    end

    it 'checks in-hands against the exact removed item, not the whole message' do
      allow(DRC).to receive(:bput).and_return(removed_abdomen, tended)
      allow(DRCI).to receive(:in_hands?).and_return(false)

      tender.tend_wound_safely('abdomen')

      expect(DRCI).to have_received(:in_hands?).with('crossbow bolt')
    end

    it 'captures a "some"-quantified dislodged item' do
      removed_plural = 'You deftly remove some crossbow bolts from your abdomen leaving the wound no worse than it was before.'
      allow(DRC).to receive(:bput).and_return(removed_plural, tended)
      allow(DRCI).to receive(:in_hands?).with('crossbow bolts').and_return(true)
      expect(DRCI).to receive(:dispose_trash).with('crossbow bolts', anything, anything)

      tender.tend_wound_safely('abdomen')
    end

    it 'keeps dislodging and disposing each removed item until the area yields a terminal' do
      removed_bolt = 'You deftly remove a crossbow bolt from your chest leaving the wound no worse than it was before.'
      removed_arrow = 'You skillfully remove the arrow from your chest leaving the wound no worse than it was before.'
      allow(DRC).to receive(:bput).and_return(removed_bolt, removed_arrow, 'You work carefully at tending your wound.')
      allow(DRCI).to receive(:in_hands?).and_return(true)
      expect(DRCI).to receive(:dispose_trash).with('crossbow bolt', anything, anything).ordered
      expect(DRCI).to receive(:dispose_trash).with('arrow', anything, anything).ordered

      expect(tender.tend_wound_safely('chest')).to be true
    end

    it 'does not attempt disposal (or an in-hands check) for a dislodge line with no removable item' do
      # The clay-fragment dislodge line matches TEND_DISLODGE_PATTERNS but has no
      # "remove <item> from" capture, so there is nothing to dispose.
      allow(DRC).to receive(:bput).and_return('As you reach for the clay fragment it crumbles to dust.', tended)
      expect(DRCI).not_to receive(:in_hands?)
      expect(DRCI).not_to receive(:dispose_trash)

      tender.tend_wound_safely('chest')
    end

    it 'preserves the person argument across dislodge recursion' do
      allow(DRCI).to receive(:in_hands?).and_return(false)
      allow(DRC).to receive(:bput).and_return(
        'You skillfully remove the crossbow bolt from your chest leaving the wound no worse than it was before.',
        tended
      )

      tender.tend_wound_safely('chest', 'Muleoak')

      expect(DRC).to have_received(:bput).with('tend Muleoak chest', any_args).twice
    end
  end

  # monitor_health registers four Flags and loops forever. Each example runs
  # one pass: the first pause delivers a server line through the registered
  # matchers (as lich-5's DRParser.check_events does for every raw XML line),
  # the second pause ends the loop. Only the game's own lines may trigger a
  # re-tend or an unwrap; another player's speech, whisper or ESP may not.
  describe '#monitor_health' do
    subject(:tend_me) { TendMe.allocate }

    before(:each) do
      reset_data
      DRSkill._set_xp('First Aid', 10)
      allow(tend_me).to receive(:bind_open_wounds?)
      allow(DRCH).to receive(:unwrap_wound)
    end

    def deliver(line)
      Flags.matchers.each do |key, regexes|
        regexes.each do |regex|
          if (match = line.match(regex))
            Flags[key] = match
            break
          end
        end
      end
    end

    def monitor_once(line, train: true)
      pauses = 0
      allow(tend_me).to receive(:pause) do
        pauses += 1
        deliver(line) if pauses == 1
        throw :monitor_stopped if pauses == 2
      end
      catch(:monitor_stopped) { tend_me.monitor_health(train) }
    end

    def player_shapes(text)
      [
        %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        %([General][Mallory] "#{text}"),
        %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        %(Mallory says, "#{text}"),
        %(<preset id='speech'>Mallory whispers</preset>, "#{text}"),
        %(Mallory whispers, "#{text}")
      ]
    end

    rewrap_text = 'You feel like now might be a good time to change the bandages on your neck.'
    retend_texts = {
      'a new lodged item'         => 'The goblin arrow lodges itself deep in your chest!',
      'a lodged item'             => 'You feel a slight pain from the crossbow bolt lodged in your chest.',
      'bleeding through bandages' => 'The bandages binding your left arm soak through with blood as it begins bleeding again.',
      'bandages falling apart'    => 'The bandages binding your chest become useless and fall apart.',
      'compress soaking through'  => 'The bandages compressing your neck soak through with blood as it begins bleeding again.'
    }

    context 'when the game says it is time to change bandages (train mode)' do
      it 'unwraps the named body part and re-tends' do
        monitor_once(rewrap_text)

        expect(DRCH).to have_received(:unwrap_wound).with('neck')
        expect(tend_me).to have_received(:bind_open_wounds?)
      end

      it 'unwraps when the line arrives behind a leading tag' do
        monitor_once("<pushBold/>#{rewrap_text}")

        expect(DRCH).to have_received(:unwrap_wound).with('neck')
      end

      it 'accepts the bindings wording' do
        monitor_once('You feel like now might be a good time to change the bindings on your right leg.')

        expect(DRCH).to have_received(:unwrap_wound).with('right leg')
      end

      it 'unwraps nothing when another player says, whispers or thinks that line' do
        player_shapes(rewrap_text).each { |line| monitor_once(line) }

        expect(DRCH).not_to have_received(:unwrap_wound)
        expect(tend_me).not_to have_received(:bind_open_wounds?)
      end
    end

    retend_texts.each do |label, text|
      context "when the game reports #{label}" do
        it 're-tends' do
          monitor_once(text)

          expect(tend_me).to have_received(:bind_open_wounds?)
        end

        it 're-tends when the line arrives behind a leading tag' do
          monitor_once("<pushBold/>#{text}")

          expect(tend_me).to have_received(:bind_open_wounds?)
        end

        it 'does not re-tend when another player says, whispers or thinks that line' do
          player_shapes(text).each { |line| monitor_once(line) }

          expect(tend_me).not_to have_received(:bind_open_wounds?)
        end
      end
    end

    it 're-tends on a lodge in the combat stream after a creature attack' do
      monitor_once('<pushStream id="combat" />A goblin fires an arrow at you.  The arrow lodges itself deep in your chest!')

      expect(tend_me).to have_received(:bind_open_wounds?)
    end
  end

  describe '#bind_open_wounds?' do
    subject(:tend_me) { TendMe.allocate }

    def tendme_health_result(overrides = {})
      { 'lodged' => {}, 'parasites' => {}, 'bleeders' => {} }.merge(overrides)
    end

    before(:each) do
      reset_data
      allow(DRCH).to receive(:check_health).and_return(tendme_health_result)
    end

    it 'lifts the item back up after lowering it to free a hand for binding' do
      $left_hand = 'broadsword'
      $right_hand = 'buckler'
      allow(DRCI).to receive(:lower_item?).and_return(true)

      expect(DRCI).to receive(:lift?).with('broadsword')

      tend_me.bind_open_wounds?
    end

    it 'does not lower or lift anything when a hand is free' do
      $left_hand = 'broadsword'
      $right_hand = nil

      expect(DRCI).not_to receive(:lower_item?)
      expect(DRCI).not_to receive(:lift?)

      tend_me.bind_open_wounds?
    end

    # combat-trainer runs tendme as its child (CTChildScript.run), so a ;kill of
    # combat-trainer stops tendme wherever it is. Lich kills the script's worker
    # threads with Thread#kill (nothing after the blocked call runs, and no
    # rescue sees it), then runs its before_dying blocks on a cleanup thread
    # that does not hold $safe_pause_lock (lich-5 script.rb
    # __run_kill_cleanup). Whatever tendme paused or lowered must be put back
    # from there, or hunting-buddy stays paused and the item stays on the floor.
    context 'when tendme is killed partway through' do
      let(:hunting_buddy) { double('hunting-buddy', name: 'hunting-buddy') }

      before(:each) do
        $left_hand = 'target shield'
        $right_hand = 'broadsword'
        allow(DRC).to receive(:safe_pause_list).and_return([hunting_buddy])
        allow(DRC).to receive(:safe_unpause_list)
        allow(DRCI).to receive(:lower_item?).with('target shield').and_return(true)
        allow(DRCI).to receive(:lift?).and_return(true)
        allow(hunting_buddy).to receive(:paused?).and_return(true)
        allow(hunting_buddy).to receive(:unpause)
      end

      # Runs bind_open_wounds? on a thread, blocks it in DRCH.check_health and
      # kills it there, as Lich kills a child's worker threads.
      def kill_while_checking_health
        reached = Queue.new
        allow(DRCH).to receive(:check_health) do
          reached << true
          sleep
        end
        worker = Thread.new { tend_me.bind_open_wounds? }
        reached.pop
        worker.kill
        worker.join
      end

      it 'leaves the paused scripts and the lowered item for before_dying' do
        kill_while_checking_health

        expect(DRCI).to have_received(:lower_item?).with('target shield')
        expect(DRCI).not_to have_received(:lift?)
        expect(DRC).not_to have_received(:safe_unpause_list)
      end

      it 'lifts the lowered item and unpauses the paused scripts from before_dying' do
        kill_while_checking_health

        tend_me.put_back_after_kill

        expect(DRCI).to have_received(:lift?).with('target shield')
        expect(hunting_buddy).to have_received(:unpause)
      end

      it 'lifts before it unpauses, as a finished tend does' do
        kill_while_checking_health

        tend_me.put_back_after_kill

        expect(DRCI).to have_received(:lift?).ordered
        expect(hunting_buddy).to have_received(:unpause).ordered
      end

      it 'unpauses the paused scripts even when the lift raises' do
        kill_while_checking_health
        allow(DRCI).to receive(:lift?).and_raise(StandardError, 'lift failed')

        expect { tend_me.put_back_after_kill }.to raise_error(StandardError, 'lift failed')

        expect(hunting_buddy).to have_received(:unpause)
      end

      it 'leaves a script alone that something else has unpaused already' do
        kill_while_checking_health
        allow(hunting_buddy).to receive(:paused?).and_return(false)

        tend_me.put_back_after_kill

        expect(hunting_buddy).not_to have_received(:unpause)
      end

      it 'goes through DRC.safe_unpause_list when before_dying runs on the thread holding the lock' do
        kill_while_checking_health
        $safe_pause_lock = Mutex.new
        $safe_pause_lock.lock

        tend_me.put_back_after_kill

        expect(DRC).to have_received(:safe_unpause_list).with([hunting_buddy])
        expect(hunting_buddy).not_to have_received(:unpause)
      ensure
        $safe_pause_lock = nil
      end

      it 'puts back nothing a finished tend already put back' do
        allow(DRCH).to receive(:check_health).and_return(tendme_health_result)
        tend_me.bind_open_wounds?

        tend_me.put_back_after_kill

        expect(DRCI).to have_received(:lift?).once
        expect(DRC).to have_received(:safe_unpause_list).once
        expect(hunting_buddy).not_to have_received(:unpause)
      end
    end
  end

  describe '#initialize' do
    subject(:tend_me) { TendMe.allocate }

    it 'registers before_dying to put back what a kill left behind' do
      hook = nil
      allow(tend_me).to receive(:before_dying) { |&block| hook = block }
      allow(tend_me).to receive(:bind_open_wounds?).and_return(false)
      allow(tend_me).to receive(:put_back_after_kill)

      tend_me.send(:initialize)
      hook.call

      expect(tend_me).to have_received(:put_back_after_kill)
    end
  end
end
